import CryptoKit
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Target pixel dimension bucket for bounded, aspect-preserving image downsampling.
///
/// Using `.thumb144` for 48pt to 72pt thumbnails and `.card768` for in-chat cards
/// avoids decoding full-resolution multi-megapixel bitmaps into RAM when only a
/// compact preview is displayed.
public enum ZDRImagePixelBucket: Int, Equatable, Hashable, CaseIterable, Sendable {
    case thumb144 = 144
    case card768 = 768
    case full = 0
}

/// Bounded, O(1)-keyed in-memory cache for decoded and downsampled `UIImage` instances.
///
/// Supports stable-ID + pixel-bucket lookups, off-MainActor downsampling with
/// `byPreparingForDisplay()`, O(1) header/midpoint/tail FNV-1a fingerprinting for
/// anonymous `Data` lookups, and generation-fenced instant zero-residue eviction
/// whenever local session history is burned (`clearAll()`).
public final class ZDRDecodedImageCache: @unchecked Sendable {
    public static let shared = ZDRDecodedImageCache()

    public static let defaultCountLimit: Int = 48
    public static let defaultTotalCostLimitBytes: Int = 64 * 1024 * 1024

    /// Computes a constant-time O(1) 64-bit FNV-1a fingerprint over image length plus
    /// bounded header, midpoint, and tail slices (<= 1,280 bytes sampled regardless of payload size).
    public static func fastFingerprint(for data: Data) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211

        var countLE = UInt64(data.count).littleEndian
        withUnsafeBytes(of: &countLE) { lenBytes in
            for byte in lenBytes {
                hash ^= UInt64(byte)
                hash &*= prime
            }
        }

        let count = data.count
        guard count > 0 else { return hash }

        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            if count <= 1024 {
                for idx in 0..<count {
                    hash ^= UInt64(base[idx])
                    hash &*= prime
                }
            } else {
                for idx in 0..<512 {
                    hash ^= UInt64(base[idx])
                    hash &*= prime
                }
                let midStart = (count - 256) / 2
                for idx in midStart..<(midStart + 256) {
                    hash ^= UInt64(base[idx])
                    hash &*= prime
                }
                let tailStart = count - 512
                for idx in tailStart..<count {
                    hash ^= UInt64(base[idx])
                    hash &*= prime
                }
            }
        }
        return hash
    }

    /// Computes a deterministic SHA3-256 hex digest key for image bytes.
    public static func cacheKey(for data: Data) -> String {
        let digest = SHA3_256.hash(data: data)
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0\(hex)" : hex
        }.joined()
    }

    #if canImport(UIKit)
    private final class CachedImageBox: NSObject {
        let image: UIImage
        let byteCount: Int
        let fingerprint: UInt64

        init(image: UIImage, byteCount: Int, fingerprint: UInt64) {
            self.image = image
            self.byteCount = byteCount
            self.fingerprint = fingerprint
        }
    }

    private let cache: NSCache<NSString, CachedImageBox>
    private let lock = NSLock()
    private var clearGeneration: UInt64 = 0

    public init(
        countLimit: Int = defaultCountLimit,
        totalCostLimitBytes: Int = defaultTotalCostLimitBytes
    ) {
        let storage = NSCache<NSString, CachedImageBox>()
        storage.countLimit = max(1, countLimit)
        storage.totalCostLimit = max(1024 * 1024, totalCostLimitBytes)
        self.cache = storage
    }

    /// Returns a cached image for a stable `(id, bucket)` without decoding on miss.
    public func cachedImage(forKey id: String, bucket: ZDRImagePixelBucket = .full) -> UIImage? {
        guard !id.isEmpty else { return nil }
        let key = Self.stableIDKey(id: id, bucket: bucket)
        lock.lock()
        defer { lock.unlock() }
        return cache.object(forKey: key)?.image
    }

    /// Returns a cached decoded `UIImage` for `(id, data, bucket)` in O(1) without decoding on miss.
    /// Supports both stable-ID keys and fingerprint keys when `id` is empty.
    public func cachedImage(
        forKey id: String,
        data: Data,
        bucket: ZDRImagePixelBucket = .full
    ) -> UIImage? {
        guard !data.isEmpty else { return nil }
        let fp = Self.fastFingerprint(for: data)
        let key = Self.storageKey(forID: id, data: data, fingerprint: fp, bucket: bucket)
        lock.lock()
        defer { lock.unlock() }
        guard let existing = cache.object(forKey: key),
              existing.byteCount == data.count,
              existing.fingerprint == fp
        else {
            return nil
        }
        return existing.image
    }

    /// Returns a cached decoded `UIImage` for `(id, bucket)` in O(1), or decodes and
    /// downsamples via `CGImageSourceCreateThumbnailAtIndex` on miss and stores bounded by bitmap cost.
    public func image(
        forKey id: String,
        data: Data,
        bucket: ZDRImagePixelBucket = .full
    ) -> UIImage? {
        guard !data.isEmpty else { return nil }
        let fp = Self.fastFingerprint(for: data)
        let key = Self.storageKey(forID: id, data: data, fingerprint: fp, bucket: bucket)

        lock.lock()
        if let existing = cache.object(forKey: key),
           existing.byteCount == data.count,
           existing.fingerprint == fp
        {
            lock.unlock()
            return existing.image
        }
        let startGeneration = clearGeneration
        lock.unlock()

        guard let decoded = Self.decodeImage(data: data, bucket: bucket) else {
            return nil
        }

        let pixelCost = Self.estimatedBitmapCost(for: decoded, fallbackByteCount: data.count)

        lock.lock()
        defer { lock.unlock() }
        guard clearGeneration == startGeneration else {
            return nil
        }
        if let raceWinner = cache.object(forKey: key),
           raceWinner.byteCount == data.count,
           raceWinner.fingerprint == fp
        {
            return raceWinner.image
        }
        cache.setObject(
            CachedImageBox(image: decoded, byteCount: data.count, fingerprint: fp),
            forKey: key,
            cost: pixelCost
        )
        return decoded
    }

    /// Returns a cached decoded `UIImage` immediately on hit, or decodes, downsamples, and
    /// pre-renders (`byPreparingForDisplay()`) off `@MainActor` via `Task.detached(priority: .userInitiated)`.
    public func loadImageAsync(
        forKey id: String,
        data: Data,
        bucket: ZDRImagePixelBucket = .full
    ) async -> UIImage? {
        guard !data.isEmpty else { return nil }
        let fp = Self.fastFingerprint(for: data)
        let key = Self.storageKey(forID: id, data: data, fingerprint: fp, bucket: bucket)

        let lookup: (hit: UIImage?, generation: UInt64) = lock.withLock {
            if let existing = cache.object(forKey: key),
               existing.byteCount == data.count,
               existing.fingerprint == fp
            {
                return (existing.image, clearGeneration)
            }
            return (nil, clearGeneration)
        }
        if let hit = lookup.hit {
            return hit
        }
        let startGeneration = lookup.generation

        let prepared: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let decoded = Self.decodeImage(data: data, bucket: bucket) else {
                return nil
            }
            return await decoded.byPreparingForDisplay() ?? decoded
        }.value

        guard let prepared else { return nil }
        let pixelCost = Self.estimatedBitmapCost(for: prepared, fallbackByteCount: data.count)

        return lock.withLock {
            guard clearGeneration == startGeneration else {
                return nil
            }
            if let raceWinner = cache.object(forKey: key),
               raceWinner.byteCount == data.count,
               raceWinner.fingerprint == fp
            {
                return raceWinner.image
            }
            cache.setObject(
                CachedImageBox(image: prepared, byteCount: data.count, fingerprint: fp),
                forKey: key,
                cost: pixelCost
            )
            return prepared
        }
    }

    /// Returns a cached decoded `UIImage` using an O(1) header/midpoint/tail FNV-1a
    /// fingerprint key (plus byte-count check) instead of full-buffer cryptographic hashing.
    public func image(for data: Data) -> UIImage? {
        image(forKey: "", data: data, bucket: .full)
    }

    /// Immediately evicts all decoded image bitmaps from RAM and advances the Burn
    /// generation fence so in-flight background decodes cannot repopulate the cache.
    public func clearAll() {
        lock.lock()
        clearGeneration &+= 1
        cache.removeAllObjects()
        lock.unlock()
    }

    /// Indicates whether the cache currently holds a decoded bitmap for `data`
    /// in the requested bucket (or any bucket when `bucket == nil`).
    internal func containsDecodedImage(
        for data: Data,
        bucket: ZDRImagePixelBucket? = nil
    ) -> Bool {
        guard !data.isEmpty else { return false }
        let fp = Self.fastFingerprint(for: data)
        let buckets = bucket.map { [$0] } ?? ZDRImagePixelBucket.allCases

        lock.lock()
        defer { lock.unlock() }
        for candidate in buckets {
            let key = Self.fingerprintKey(byteCount: data.count, fingerprint: fp, bucket: candidate)
            if let existing = cache.object(forKey: key),
               existing.byteCount == data.count,
               existing.fingerprint == fp
            {
                return true
            }
        }
        return false
    }

    /// Indicates whether the cache currently holds a decoded bitmap for a stable `(id, bucket)`.
    internal func containsDecodedImage(
        forKey id: String,
        bucket: ZDRImagePixelBucket = .full
    ) -> Bool {
        guard !id.isEmpty else { return false }
        let key = Self.stableIDKey(id: id, bucket: bucket)
        lock.lock()
        defer { lock.unlock() }
        return cache.object(forKey: key) != nil
    }

    private static func stableIDKey(id: String, bucket: ZDRImagePixelBucket) -> NSString {
        "id|\(bucket.rawValue)|\(id)" as NSString
    }

    private static func fingerprintKey(
        byteCount: Int,
        fingerprint: UInt64,
        bucket: ZDRImagePixelBucket
    ) -> NSString {
        "fp|\(bucket.rawValue)|\(byteCount)|\(String(fingerprint, radix: 16))" as NSString
    }

    private static func storageKey(
        forID id: String,
        data: Data,
        fingerprint: UInt64,
        bucket: ZDRImagePixelBucket
    ) -> NSString {
        if !id.isEmpty {
            return stableIDKey(id: id, bucket: bucket)
        }
        return fingerprintKey(byteCount: data.count, fingerprint: fingerprint, bucket: bucket)
    }

    private static func decodeImage(data: Data, bucket: ZDRImagePixelBucket) -> UIImage? {
        guard !data.isEmpty else { return nil }
        switch bucket {
        case .full:
            return UIImage(data: data)
        case .thumb144, .card768:
            #if canImport(ImageIO)
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false
            ]
            if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
               CGImageSourceGetCount(source) > 0
            {
                let thumbnailOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: bucket.rawValue
                ]
                if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
                    return UIImage(cgImage: cgImage)
                }
            }
            #endif
            return UIImage(data: data)
        }
    }

    internal static func estimatedBitmapCost(for image: UIImage, fallbackByteCount: Int) -> Int {
        if let cgImage = image.cgImage {
            let bytes = cgImage.bytesPerRow * cgImage.height
            if bytes > 0 {
                return bytes
            }
        }
        let scale = max(1.0, image.scale)
        let width = max(1, Int((image.size.width * scale).rounded()))
        let height = max(1, Int((image.size.height * scale).rounded()))
        let estimated = width * height * 4
        return max(estimated, max(1, fallbackByteCount))
    }
    #else
    public init(
        countLimit: Int = defaultCountLimit,
        totalCostLimitBytes: Int = defaultTotalCostLimitBytes
    ) {}

    public func clearAll() {}
    #endif
}

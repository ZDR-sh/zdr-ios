import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Bounded, SHA3-256-keyed in-memory cache for decoded `UIImage` instances.
///
/// Eliminates redundant main-thread PNG/JPEG decoding during 120 Hz animations,
/// scrolling, and composer edits while guaranteeing instant zero-residue eviction
/// whenever local session history is burned (`clearAll()`).
public final class ZDRDecodedImageCache: @unchecked Sendable {
    public static let shared = ZDRDecodedImageCache()

    public static let defaultCountLimit: Int = 48
    public static let defaultTotalCostLimitBytes: Int = 64 * 1024 * 1024

    #if canImport(UIKit)
    private let cache: NSCache<NSString, UIImage>
    private let lock = NSLock()
    private var trackedCount: Int = 0

    public init(
        countLimit: Int = defaultCountLimit,
        totalCostLimitBytes: Int = defaultTotalCostLimitBytes
    ) {
        let storage = NSCache<NSString, UIImage>()
        storage.countLimit = max(1, countLimit)
        storage.totalCostLimit = max(1024 * 1024, totalCostLimitBytes)
        self.cache = storage
    }

    /// Computes a deterministic SHA3-256 hex digest key for image bytes.
    public static func cacheKey(for data: Data) -> String {
        let digest = SHA3_256.hash(data: data)
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0\(hex)" : hex
        }.joined()
    }

    /// Returns a cached decoded `UIImage` or decodes once and caches it bounded by bitmap byte cost.
    public func image(for data: Data) -> UIImage? {
        guard !data.isEmpty else { return nil }
        let key = Self.cacheKey(for: data) as NSString

        lock.lock()
        if let existing = cache.object(forKey: key) {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard let decoded = UIImage(data: data) else {
            return nil
        }

        let pixelCost = Self.estimatedBitmapCost(for: decoded, fallbackByteCount: data.count)

        lock.lock()
        if let raceWinner = cache.object(forKey: key) {
            lock.unlock()
            return raceWinner
        }
        cache.setObject(decoded, forKey: key, cost: pixelCost)
        trackedCount += 1
        lock.unlock()
        return decoded
    }

    /// Immediately evicts all decoded image bitmaps from RAM (invoked on Burn and memory pressure).
    public func clearAll() {
        lock.lock()
        cache.removeAllObjects()
        trackedCount = 0
        lock.unlock()
    }

    /// Indicates whether the cache currently holds a decoded bitmap for `data`.
    internal func containsDecodedImage(for data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let key = Self.cacheKey(for: data) as NSString
        lock.lock()
        defer { lock.unlock() }
        return cache.object(forKey: key) != nil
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

    public static func cacheKey(for data: Data) -> String {
        let digest = SHA3_256.hash(data: data)
        return digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0\(hex)" : hex
        }.joined()
    }

    public func clearAll() {}
    #endif
}

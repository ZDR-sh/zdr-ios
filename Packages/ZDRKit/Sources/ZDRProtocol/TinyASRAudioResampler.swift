import AVFoundation

internal enum TinyASRAudioResamplerError: Error, LocalizedError, Sendable {
    case unsupportedTargetFormat
    case converterUnavailable
    case conversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedTargetFormat:
            return "16 kHz mono audio output is unavailable."
        case .converterUnavailable:
            return "Microphone audio format could not be converted."
        case .conversionFailed(let detail):
            return "Microphone audio conversion failed: \(detail)"
        }
    }
}

/// Persistent 16 kHz mono float resampler for live microphone buffers.
///
/// `AVAudioConverter` carries filter history between calls. Recreating it per
/// buffer (or signalling end-of-stream per buffer) duplicates/drops frames and
/// causes audible drift. This type keeps one converter alive for the capture,
/// feeds each buffer once and returns `.noDataNow`, then flushes the tail once
/// at the end of the capture.
internal final class TinyASRAudioResampler {
    private let targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    init() {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )
    }

    func reset() {
        converter = nil
        sourceFormat = nil
    }

    /// Returns a caller-owned PCM array; the caller must zeroize it with
    /// `TinyASRAudioSampleHygiene.zeroize` before releasing it.
    func convert(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
        guard let targetFormat else {
            throw TinyASRAudioResamplerError.unsupportedTargetFormat
        }
        let format = buffer.format
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw TinyASRAudioResamplerError.conversionFailed("invalid microphone format")
        }
        if format.commonFormat == .pcmFormatFloat32,
           format.sampleRate == targetFormat.sampleRate,
           format.channelCount == 1,
           !format.isInterleaved {
            guard let data = buffer.floatChannelData?[0] else {
                throw TinyASRAudioResamplerError.conversionFailed("missing microphone samples")
            }
            return Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        }
        if converter == nil || !Self.matches(sourceFormat, format) {
            guard let created = AVAudioConverter(from: format, to: targetFormat) else {
                throw TinyASRAudioResamplerError.converterUnavailable
            }
            created.primeMethod = .none
            converter = created
            sourceFormat = format
        }
        guard let converter else {
            throw TinyASRAudioResamplerError.converterUnavailable
        }
        let ratio = targetFormat.sampleRate / format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 4_096
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw TinyASRAudioResamplerError.conversionFailed("output buffer allocation failed")
        }
        defer { TinyASRAudioSampleHygiene.zeroize(output) }
        var supplied = false
        var conversionError: NSError?
        let inputBlock: AVAudioConverterInputBlock = { _, status in
            if !supplied {
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            // Keep the converter alive for the next microphone buffer. The
            // carried filter tail is flushed once by `flush()` at stop.
            status.pointee = .noDataNow
            return nil
        }
        let status = converter.convert(to: output, error: &conversionError, withInputFrom: inputBlock)
        try Self.validate(status: status, error: conversionError)
        return try Self.samples(from: output)
    }

    /// Drain any frames still held in the converter's filter history.
    /// The returned PCM array is caller-owned and must be zeroized before release.
    func flush() throws -> [Float] {
        guard let converter, let targetFormat else { return [] }
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 16_384) else {
            throw TinyASRAudioResamplerError.conversionFailed("output buffer allocation failed")
        }
        defer { TinyASRAudioSampleHygiene.zeroize(output) }
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            inputStatus.pointee = .endOfStream
            return nil
        }
        try Self.validate(status: status, error: conversionError)
        return try Self.samples(from: output)
    }

    private static func matches(_ lhs: AVAudioFormat?, _ rhs: AVAudioFormat) -> Bool {
        guard let lhs else { return false }
        return lhs.commonFormat == rhs.commonFormat
            && lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.isInterleaved == rhs.isInterleaved
    }

    private static func validate(
        status: AVAudioConverterOutputStatus,
        error: NSError?
    ) throws {
        if let error {
            throw TinyASRAudioResamplerError.conversionFailed(error.localizedDescription)
        }
        if status == .error {
            throw TinyASRAudioResamplerError.conversionFailed("converter returned an error status")
        }
    }

    private static func samples(from output: AVAudioPCMBuffer) throws -> [Float] {
        guard output.frameLength > 0 else { return [] }
        guard let data = output.floatChannelData?[0] else {
            throw TinyASRAudioResamplerError.conversionFailed("missing converted samples")
        }
        return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
    }
}

import AVFoundation
import Darwin

/// Explicit zeroization for microphone PCM buffers and their Swift array copies.
///
/// `memset_s` is a non-elidable C11 primitive: unlike an element-wise Swift loop,
/// the compiler cannot remove the write because the destination is dead afterwards.
enum TinyASRAudioSampleHygiene {
    static func zeroize(_ samples: inout [Float], range: Range<Int>? = nil) {
        guard !samples.isEmpty else { return }
        let lower = max(0, range?.lowerBound ?? 0)
        let upper = min(samples.count, range?.upperBound ?? samples.count)
        guard lower < upper else { return }
        let byteOffset = lower * MemoryLayout<Float>.stride
        let byteCount = (upper - lower) * MemoryLayout<Float>.stride
        samples.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            _ = memset_s(baseAddress.advanced(by: byteOffset), byteCount, 0, byteCount)
        }
    }

    static func zeroize(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(max(buffer.frameLength, buffer.frameCapacity))
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return }
        let isInterleaved = buffer.format.isInterleaved
        let bufferCount = isInterleaved ? 1 : channels
        let samplesPerBuffer = isInterleaved ? (frames * channels) : frames

        if let data = buffer.floatChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Float>.stride
            for index in 0..<bufferCount {
                _ = memset_s(data[index], byteCount, 0, byteCount)
            }
        } else if let data = buffer.int16ChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Int16>.stride
            for index in 0..<bufferCount {
                _ = memset_s(data[index], byteCount, 0, byteCount)
            }
        } else if let data = buffer.int32ChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Int32>.stride
            for index in 0..<bufferCount {
                _ = memset_s(data[index], byteCount, 0, byteCount)
            }
        }
        buffer.frameLength = 0
    }
}

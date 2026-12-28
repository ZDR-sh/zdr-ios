/// Scheduling state for automatic spoken-language detection while audio is arriving.
///
/// The retained initial-audio ring is trimmed from 30 s to 20 s. When that happens,
/// the detection cursor must be rebased by the dropped prefix so the 12,000-sample
/// retry interval remains reachable after the 30 s cap.
internal struct TinyASRDetectionSchedule: Equatable {
    static let maximumRetainedSamples = 30 * 16_000
    static let trimTargetSamples = 20 * 16_000
    static let minimumDetectionSamples = 2 * 16_000
    static let detectionIntervalSamples = 12_000

    private(set) var lastDetectionSampleCount = 0

    mutating func reset() {
        lastDetectionSampleCount = 0
    }

    /// Returns the prefix length that must be dropped from the retained audio ring.
    mutating func trimIfNeeded(sampleCount: Int) -> Int {
        guard sampleCount > Self.maximumRetainedSamples else { return 0 }
        let drop = sampleCount - Self.trimTargetSamples
        lastDetectionSampleCount = max(0, lastDetectionSampleCount - drop)
        return drop
    }

    func shouldAttemptDetection(sampleCount: Int) -> Bool {
        sampleCount >= Self.minimumDetectionSamples
            && (lastDetectionSampleCount == 0
                || sampleCount - lastDetectionSampleCount >= Self.detectionIntervalSamples)
    }

    mutating func recordAttempt(sampleCount: Int) {
        lastDetectionSampleCount = sampleCount
    }
}

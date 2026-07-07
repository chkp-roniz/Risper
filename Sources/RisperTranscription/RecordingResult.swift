import Foundation

public struct RecordingResult {
    public let url: URL
    public let duration: TimeInterval
    public let peakLevel: Float
    public let averageLevel: Float

    public init(url: URL, duration: TimeInterval, peakLevel: Float, averageLevel: Float) {
        self.url = url
        self.duration = duration
        self.peakLevel = peakLevel
        self.averageLevel = averageLevel
    }
}

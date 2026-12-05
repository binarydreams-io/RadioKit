/// Input gains for the ten-band audio processor, in ascending frequency order.
public struct RadioEqualizerConfiguration: Equatable, Sendable {
  public static let bandFrequenciesHz = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
  public let gainMillibels: [Int]

  public init(gainMillibels: [Int] = []) {
    self.gainMillibels = Self.bandFrequenciesHz.indices.map { index in
      guard gainMillibels.indices.contains(index) else { return 0 }
      return min(max(gainMillibels[index], -1200), 1600)
    }
  }
}

/// The current stream's ability to deliver PCM samples to the equalizer.
public enum RadioEqualizerAvailability: Int, Equatable, Sendable {
  case unsupportedSystem, noStream, checking, available, unavailable
}

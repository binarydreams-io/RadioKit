import AVFoundation
import Foundation
import Testing

@MainActor
func waitForChange(within timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + timeout
  while !condition(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  try #require(condition())
}

func writeSilentWAV(to url: URL, seconds: Int = 12) throws {
  let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
  let file = try AVAudioFile(forWriting: url, settings: format.settings)
  let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
  pcm.frameLength = pcm.frameCapacity
  let samples = try #require(pcm.floatChannelData)
  samples[0].update(repeating: 0, count: Int(pcm.frameLength))
  for _ in 0 ..< seconds {
    try file.write(from: pcm)
  }
}

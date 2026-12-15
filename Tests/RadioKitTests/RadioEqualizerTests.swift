import AVFoundation
import Foundation
import Testing

@testable import RadioKit

struct RadioEqualizerTests {
  @Test func normalizesInputGains() {
    let configuration = RadioEqualizerConfiguration(gainMillibels: [1800, -1500, 300])
    #expect(configuration.gainMillibels == [1600, -1200, 300, 0, 0, 0, 0, 0, 0, 0])
    #expect(RadioEqualizerConfiguration().gainMillibels.allSatisfy { $0 == 0 })
  }

  @Test(arguments: [false, true])
  func isolatesTheFirstBandInFloatPCM(interleaved: Bool) throws {
    let input = try makeBuffer(interleaved: interleaved, frequencies: [31, 63])
    let reference = (rms(input, channel: 0), rms(input, channel: 1))
    let configuration = RadioEqualizerConfiguration(gainMillibels: [1200])
    let dsp = RadioEqualizerDSP(sampleRate: 48_000, channelCount: 2, interleaved: interleaved)
    dsp.configure(gainAtBand: { configuration.gainMillibels[$0] })

    #expect(dsp.process(input.mutableAudioBufferList, frameCount: Int(input.frameLength)))

    let lowChange = 20 * log10(rms(input, channel: 0) / reference.0)
    let adjacentChange = 20 * log10(rms(input, channel: 1) / reference.1)
    #expect((-5.0 ... 0.0).contains(lowChange))
    #expect(lowChange > adjacentChange + 6)
  }

  @Test func leavesStereoChannelsIndependent() throws {
    let input = try makeBuffer(interleaved: true, frequencies: [1000, 0])
    let dsp = RadioEqualizerDSP(sampleRate: 48_000, channelCount: 2, interleaved: true)
    dsp.configure(gainAtBand: { $0 == 5 ? 1200 : 0 })

    #expect(dsp.process(input.mutableAudioBufferList, frameCount: Int(input.frameLength)))
    #expect(rms(input, channel: 0) > 0.05)
    #expect(rms(input, channel: 1) == 0)
  }

  @Test(arguments: [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].enumerated().map { ($0.offset, $0.element) })
  func eachBandShapesItsCenterFrequency(index: Int, frequency: Int) throws {
    let input = try makeBuffer(interleaved: false, frequencies: [Double(frequency), 0])
    let reference = rms(input, channel: 0)
    let dsp = RadioEqualizerDSP(sampleRate: 48_000, channelCount: 2, interleaved: false)
    dsp.configure(gainAtBand: { $0 == index ? 1200 : 0 })

    #expect(dsp.process(input.mutableAudioBufferList, frameCount: Int(input.frameLength)))

    let change = 20 * log10(rms(input, channel: 0) / reference)
    #expect((-5.0 ... 0).contains(change))
  }

  @Test func bypassLeavesSamplesUntouched() throws {
    let input = try makeBuffer(interleaved: true, frequencies: [31, 1000])
    let samples = try #require(input.floatChannelData)[0]
    let original = Array(UnsafeBufferPointer(start: samples, count: Int(input.frameLength) * input.stride))
    let dsp = RadioEqualizerDSP(sampleRate: 48_000, channelCount: 2, interleaved: true)
    dsp.configure(gainAtBand: { $0 == 0 ? 1200 : 0 })

    #expect(dsp.process(input.mutableAudioBufferList, frameCount: Int(input.frameLength), enabled: false))

    #expect(original.elementsEqual(UnsafeBufferPointer(start: samples, count: original.count)))
  }

  @Test(arguments: [true, false])
  func rejectsInvalidFrameCountsEvenInBypass(interleaved: Bool) throws {
    let input = try makeBuffer(interleaved: interleaved, frequencies: [1000, 0])
    let dsp = RadioEqualizerDSP(sampleRate: 48_000, channelCount: 2, interleaved: interleaved)
    let list = input.mutableAudioBufferList
    #expect(!dsp.process(list, frameCount: -1, enabled: false))
    #expect(!dsp.process(list, frameCount: Int.max))
    #expect(!dsp.process(list, frameCount: Int(input.frameLength) + 1))
    #expect(dsp.process(list, frameCount: Int(input.frameLength)))
  }

  private func makeBuffer(interleaved: Bool, frequencies: [Double]) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: interleaved
    ))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
    buffer.frameLength = buffer.frameCapacity
    let channels = try #require(buffer.floatChannelData)

    for channel in 0 ..< 2 {
      for frame in 0 ..< Int(buffer.frameLength) {
        channels[channel][frame * buffer.stride] = Float(0.2 * sin(2 * .pi * frequencies[channel] * Double(frame) / 48_000))
      }
    }
    return buffer
  }

  private func rms(_ buffer: AVAudioPCMBuffer, channel: Int) -> Double {
    let samples = buffer.floatChannelData![channel]
    let frameCount = Int(buffer.frameLength)
    let sum = (frameCount / 2 ..< frameCount).reduce(0.0) { sum, frame in
      let sample = Double(samples[frame * buffer.stride])
      return sum + sample * sample
    }
    return sqrt(sum / Double(frameCount / 2))
  }
}

#if os(iOS) && compiler(>=6.4)
  extension RadioEqualizerTests {
    @available(iOS 27, *)
    @MainActor
    @Test func localAudioReachesEqualizerAndDetachesOnPause() async throws {
      let player = RadioPlayer()
      guard player.isEqualizerOutputSupported else { return }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
      defer {
        player.station = nil
        try? FileManager.default.removeItem(at: url)
      }
      try writeSilentWAV(to: url)
      player.station = RadioStation(id: UUID(), name: "Local", streamURL: url)
      player.updateEqualizer(.init(gainMillibels: [300]))
      player.isPlaybackRequested = true
      player.prepareCurrentCandidate()
      let item = try #require(player.playerItem)
      try await waitForChange(within: .seconds(8)) { player.equalizerAvailability != .checking }
      #expect(player.equalizerAvailability == .available)
      #expect((player.equalizerTap?.processedFrames ?? 0) > 0)

      player.pause()
      #expect(player.equalizerTap == nil)
      #expect(item.audioMix == nil)
      #expect(player.equalizerAvailability == .noStream)
    }
  }
#endif

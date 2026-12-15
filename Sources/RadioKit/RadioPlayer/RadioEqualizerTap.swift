import AVFoundation

final class RadioEqualizerDSP {
  private static let cutoffs: [Double] = [44, 89, 177, 354, 707, 1414, 2828, 5657, 11314]
  private static let shelfQ = [0.541196100146197, 1.306562964876377]
  private static let limiterThreshold = 0.891250938

  private let channelCount: Int
  private let interleaved: Bool
  private let crossovers: [Double]
  private let attack: Double
  private let release: Double
  private let coefficients: UnsafeMutableBufferPointer<Coefficients>
  private let filterStates: UnsafeMutableBufferPointer<FilterState>
  private let channels: UnsafeMutableBufferPointer<UnsafeMutablePointer<Float>?>
  private var filterCount = 0
  private var inputGain = 1.0
  private var limiterGain = 1.0

  init(sampleRate: Double, channelCount: Int, interleaved: Bool) {
    self.channelCount = channelCount
    self.interleaved = interleaved
    self.crossovers = Self.cutoffs.prefix(while: { $0 < sampleRate / 2 }).map { tan(.pi * $0 / sampleRate) }
    self.attack = 1 - exp(-1 / (0.001 * sampleRate))
    self.release = 1 - exp(-1 / (0.100 * sampleRate))
    let maxFilters = crossovers.count * Self.shelfQ.count
    self.coefficients = .allocate(capacity: maxFilters)
    coefficients.initialize(repeating: Coefficients())
    self.filterStates = .allocate(capacity: maxFilters * channelCount)
    filterStates.initialize(repeating: FilterState())
    self.channels = .allocate(capacity: channelCount)
    channels.initialize(repeating: nil)
  }

  deinit {
    channels.deinitialize()
    channels.deallocate()
    filterStates.deinitialize()
    filterStates.deallocate()
    coefficients.deinitialize()
    coefficients.deallocate()
  }

  func configure(gainAtBand: (Int) -> Int) {
    filterCount = 0
    var lowerGain = gainAtBand(0)
    var maxGain = lowerGain
    for (band, crossover) in crossovers.enumerated() {
      let upperGain = gainAtBand(band + 1)
      let difference = lowerGain - upperGain
      if difference != 0 {
        // Two Butterworth sections create a fourth-order shelf at each band boundary.
        let gain = pow(10, Double(difference) / 16_000)
        for q in Self.shelfQ {
          coefficients[filterCount] = Coefficients(zero: crossover * gain, pole: crossover / gain, q: q)
          filterCount += 1
        }
      }
      maxGain = max(maxGain, upperGain)
      lowerGain = upperGain
    }

    let headroom = maxGain > 0 ? maxGain + 200 : 0
    inputGain = pow(10, Double(lowerGain - headroom) / 2_000)
    reset()
  }

  func reset() {
    filterStates.baseAddress?.update(repeating: FilterState(), count: filterStates.count)
    limiterGain = 1
  }

  private func bindChannels(_ list: UnsafeMutablePointer<AudioBufferList>, frameCount: Int, stride: Int) -> Bool {
    let buffers = UnsafeMutableAudioBufferListPointer(list)
    guard channelCount > 0, frameCount >= 0, buffers.count == (interleaved ? 1 : channelCount) else { return false }
    for index in buffers.indices {
      let buffer = buffers[index]
      guard let data = buffer.mData, Int(buffer.mNumberChannels) == stride,
        frameCount <= Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / stride
      else { return false }
      let samples = data.assumingMemoryBound(to: Float.self)
      if interleaved {
        for channel in channels.indices {
          channels[channel] = samples + channel
        }
      } else {
        channels[index] = samples
      }
    }
    return true
  }

  func process(_ list: UnsafeMutablePointer<AudioBufferList>, frameCount: Int, enabled: Bool = true) -> Bool {
    let stride = interleaved ? channelCount : 1
    guard bindChannels(list, frameCount: frameCount, stride: stride) else { return false }
    guard enabled else { return true }

    for frame in 0 ..< frameCount {
      let offset = frame * stride
      var peak = 0.0
      for channel in channels.indices {
        let sample = channels[channel]!.advanced(by: offset)
        var signal = Double(sample.pointee) * inputGain
        let stateOffset = channel * coefficients.count

        for filter in 0 ..< filterCount {
          let coefficient = coefficients[filter]
          let state = filterStates.baseAddress! + stateOffset + filter
          let result = coefficient.b0 * signal + state.pointee.first
          state.pointee.first = coefficient.b1 * signal - coefficient.a1 * result + state.pointee.second
          state.pointee.second = coefficient.b2 * signal - coefficient.a2 * result
          signal = result
        }
        sample.pointee = Float(signal)
        peak = max(peak, abs(signal))
      }

      let target = peak > Self.limiterThreshold ? pow(Self.limiterThreshold / peak, 0.9) : 1
      limiterGain += (target - limiterGain) * (target < limiterGain ? attack : release)
      let gain = Float(limiterGain)
      for channel in channels {
        let sample = channel!.advanced(by: offset)
        sample.pointee = min(max(sample.pointee * gain, -1), 1)
      }
    }

    for state in filterStates.indices {
      if abs(filterStates[state].first) < 1e-20 {
        filterStates[state].first = 0
      }
      if abs(filterStates[state].second) < 1e-20 {
        filterStates[state].second = 0
      }
    }
    return true
  }

  private struct FilterState {
    var first = 0.0
    var second = 0.0
  }

  private struct Coefficients {
    var b0 = 1.0
    var b1 = 0.0
    var b2 = 0.0
    var a1 = 0.0
    var a2 = 0.0

    init() {}

    init(zero: Double, pole: Double, q: Double) {
      let poleSquared = pole * pole
      let zeroSquared = zero * zero
      let scale = 1 / (1 + pole / q + poleSquared)
      self.b0 = (1 + zero / q + zeroSquared) * scale
      self.b1 = 2 * (zeroSquared - 1) * scale
      self.b2 = (1 - zero / q + zeroSquared) * scale
      self.a1 = 2 * (poleSquared - 1) * scale
      self.a2 = (1 - pole / q + poleSquared) * scale
    }
  }
}

#if os(iOS)
  import MediaToolbox
  import Synchronization

  @MainActor
  final class RadioEqualizerTap {
    let audioMix: AVAudioMix
    let trackID: CMPersistentTrackID?
    var availability: RadioEqualizerAvailability {
      readAvailability()
    }

    var processedFrames: UInt64 {
      readProcessedFrames()
    }

    private let publishSettings: (RadioEqualizerConfiguration) -> Void
    private let readAvailability: () -> RadioEqualizerAvailability
    private let readProcessedFrames: () -> UInt64

    @available(iOS 27.0, *)
    init?(settings: RadioEqualizerConfiguration, track: AVAssetTrack? = nil) {
      #if compiler(>=6.4)
      let context = RadioEqualizerTapContext()
      guard let tap = context.makeTap() else { return nil }
      self.trackID = track?.trackID
      let parameters = AVMutableAudioMixInputParameters(track: track)
      if track == nil {
        parameters.trackID = AVAudioMixInputParametersTrackID.mixID.rawValue
      }
      parameters.audioTapProcessor = tap
      let mix = AVMutableAudioMix()
      mix.inputParameters = [parameters]
      self.audioMix = mix
      self.publishSettings = { context.publish($0) }
      self.readAvailability = { context.availability }
      self.readProcessedFrames = { context.processedFrames.load(ordering: .relaxed) }
      update(settings: settings)
      #else
      return nil
      #endif
    }

    func update(settings: RadioEqualizerConfiguration) {
      publishSettings(settings)
    }
  }

  #if compiler(>=6.4)
  @available(iOS 27.0, *)
  private final class RadioEqualizerTapContext {
    private let configuration = Atomic<UInt128>(0)
    private let status = Atomic(RadioEqualizerAvailability.checking.rawValue)
    let processedFrames = Atomic<UInt64>(0)

    // The tap callbacks own the DSP from prepare through unprepare.
    private var dsp: RadioEqualizerDSP?
    private var currentConfiguration: UInt128 = 0

    var availability: RadioEqualizerAvailability {
      RadioEqualizerAvailability(rawValue: status.load(ordering: .relaxed)) ?? .checking
    }

    func publish(_ settings: RadioEqualizerConfiguration) {
      // Each gain uses 12 bits. A single atomic value publishes the entire curve.
      var value: UInt128 = 0
      if settings.gainMillibels.contains(where: { $0 != 0 }) {
        value = 1 << 120
        for (band, gain) in settings.gainMillibels.enumerated() {
          value |= UInt128(gain + 1200) << (12 * band)
        }
      }
      configuration.store(value, ordering: .relaxed)
    }

    func makeTap() -> MTAudioProcessingTap? {
      var callbacks = MTAudioProcessingTapCallbacks(
        version: kMTAudioProcessingTapCallbacksVersion_0,
        clientInfo: Unmanaged.passUnretained(self).toOpaque(),
        init: { _, info, storage in
          storage.pointee = Unmanaged<RadioEqualizerTapContext>.fromOpaque(info!).retain().toOpaque()
        },
        finalize: { tap in
          Unmanaged<RadioEqualizerTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
        },
        prepare: { tap, _, format in RadioEqualizerTapContext.context(for: tap).prepare(format.pointee) },
        unprepare: { tap in RadioEqualizerTapContext.context(for: tap).unprepare() },
        process: { tap, frames, _, buffers, framesOut, flagsOut in
          framesOut.pointee = 0
          flagsOut.pointee = 0
          guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else {
            framesOut.pointee = 0
            return
          }
          if framesOut.pointee > 0 {
            RadioEqualizerTapContext.context(for: tap).process(
              buffers, frameCount: framesOut.pointee, flags: flagsOut.pointee
            )
          }
        }
      )
      let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)
      var tap: MTAudioProcessingTap?
      let result = withExtendedLifetime(self) {
        MTAudioProcessingTapCreateWithPreferredFormat(
          nil, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, format?.formatDescription, &tap
        )
      }
      return result == noErr ? tap : nil
    }

    private static func context(for tap: MTAudioProcessingTap) -> RadioEqualizerTapContext {
      Unmanaged<RadioEqualizerTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    private func prepare(_ format: AudioStreamBasicDescription) {
      let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
      let channels = Int(format.mChannelsPerFrame)
      let bytesPerFrame = (interleaved ? channels : 1) * MemoryLayout<Float>.stride
      guard format.mFormatID == kAudioFormatLinearPCM,
        format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
        format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
        format.mBitsPerChannel == 32, format.mBytesPerFrame == bytesPerFrame,
        format.mSampleRate.isFinite, format.mSampleRate > 0, (1 ... 32).contains(channels)
      else {
        status.store(RadioEqualizerAvailability.unavailable.rawValue, ordering: .relaxed)
        return
      }
      dsp = RadioEqualizerDSP(sampleRate: format.mSampleRate, channelCount: channels, interleaved: interleaved)
      status.store(RadioEqualizerAvailability.checking.rawValue, ordering: .relaxed)
    }

    private func unprepare() {
      dsp = nil
      currentConfiguration = 0
      status.store(RadioEqualizerAvailability.checking.rawValue, ordering: .relaxed)
    }

    private func process(
      _ buffers: UnsafeMutablePointer<AudioBufferList>, frameCount: Int, flags: MTAudioProcessingTapFlags
    ) {
      guard let dsp else { return }
      let value = configuration.load(ordering: .relaxed)
      if value != currentConfiguration {
        currentConfiguration = value
        if value != 0 {
          dsp.configure(gainAtBand: { Int((value >> (12 * $0)) & 0xfff) - 1200 })
        }
      }
      if flags & kMTAudioProcessingTapFlag_StartOfStream != 0 {
        dsp.reset()
      }

      if dsp.process(buffers, frameCount: frameCount, enabled: value != 0) {
        processedFrames.wrappingAdd(UInt64(frameCount), ordering: .relaxed)
        status.store(RadioEqualizerAvailability.available.rawValue, ordering: .relaxed)
      } else {
        status.store(RadioEqualizerAvailability.unavailable.rawValue, ordering: .relaxed)
      }
    }
  }
  #endif
#endif

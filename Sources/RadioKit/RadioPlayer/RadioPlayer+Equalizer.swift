#if os(iOS)
  import AVFoundation

  extension RadioPlayer {
    /// Whether the current output can receive locally processed audio.
    public var isEqualizerOutputSupported: Bool {
      #if compiler(>=6.4)
        if #available(iOS 27, *) {
          return !isRemoteEqualizerRoute
        }
      #endif
      return false
    }

    /// Applies equalizer settings. Pass nil when the host app disables access.
    public func updateEqualizer(_ settings: RadioEqualizerConfiguration?) {
      #if compiler(>=6.4)
      guard #available(iOS 27, *) else { return }
      guard equalizerConfiguration != settings else { return }
      equalizerConfiguration = settings

      guard let settings else {
        playerItem?.audioMix = nil
        detachEqualizer()
        return
      }
      if let equalizerTap {
        equalizerTap.update(settings: isRemoteEqualizerRoute ? .init() : settings)
      } else if let playerItem {
        attachEqualizer(to: playerItem)
      }
      #endif
    }

    func attachEqualizer(to item: AVPlayerItem) {
      detachEqualizer()
      guard #available(iOS 27, *), let equalizerConfiguration else { return }
      let initiallyRemote = isRemoteEqualizerRoute
      guard let tap = RadioEqualizerTap(settings: initiallyRemote ? .init() : equalizerConfiguration) else {
        equalizerAvailability = .unavailable
        return
      }

      equalizerTap = tap
      item.audioMix = tap.audioMix
      equalizerAvailability = .checking
      equalizerMonitor = Task { @MainActor [weak self, weak tap] in
        let clock = ContinuousClock()
        var frames: UInt64 = 0
        var lastFrame = clock.now
        var wasRemote = initiallyRemote

        while !Task.isCancelled {
          do {
            try await clock.sleep(for: .milliseconds(500))
          } catch {
            return
          }
          guard let self, let tap, equalizerTap === tap, let settings = self.equalizerConfiguration else { return }

          let remote = isRemoteEqualizerRoute
          if remote != wasRemote {
            tap.update(settings: remote ? .init() : settings)
            wasRemote = remote
          }
          if frames != tap.processedFrames || !isActuallyPlaying {
            frames = tap.processedFrames
            lastFrame = clock.now
          }

          if remote || tap.availability == .unavailable || lastFrame.duration(to: clock.now) >= .seconds(3) {
            equalizerAvailability = .unavailable
          } else {
            equalizerAvailability = tap.availability
          }
        }
      }
    }

    func detachEqualizer() {
      equalizerMonitor?.cancel()
      equalizerMonitor = nil
      equalizerTap = nil
      #if compiler(>=6.4)
        if #available(iOS 27, *) {
          equalizerAvailability = .noStream
        }
      #endif
    }

    private var isRemoteEqualizerRoute: Bool {
      player.isExternalPlaybackActive || AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }
  }
#endif

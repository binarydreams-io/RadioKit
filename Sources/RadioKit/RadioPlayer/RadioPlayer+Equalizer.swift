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

    func attachEqualizer(to item: AVPlayerItem, track: AVAssetTrack? = nil) {
      guard #available(iOS 27, *), let equalizerConfiguration else { return }
      let initiallyRemote = isRemoteEqualizerRoute
      let settings = initiallyRemote ? RadioEqualizerConfiguration() : equalizerConfiguration
      guard let tap = RadioEqualizerTap(settings: settings, track: track) else {
        detachEqualizer()
        equalizerAvailability = .unavailable
        return
      }

      equalizerMonitor?.cancel()
      equalizerTap = tap
      item.audioMix = tap.audioMix
      equalizerAvailability = .checking
      monitorEqualizer(tap, initiallyRemote: initiallyRemote)
    }

    @available(iOS 27, *)
    private func monitorEqualizer(_ tap: RadioEqualizerTap, initiallyRemote: Bool) {
      equalizerMonitor = Task { @MainActor [weak self, weak tap] in
        var frames: UInt64 = 0
        var lastFrame = ContinuousClock.now
        var wasRemote = initiallyRemote

        while await (try? Task.sleep(for: .milliseconds(500))) != nil {
          guard let self, let tap, equalizerTap === tap, let settings = equalizerConfiguration else { return }

          let remote = isRemoteEqualizerRoute
          if remote != wasRemote {
            tap.update(settings: remote ? .init() : settings)
            wasRemote = remote
          }
          let processed = tap.processedFrames
          if frames != processed || !isActuallyPlaying || remote {
            frames = processed
            lastFrame = .now
          }

          let idleTime = lastFrame.duration(to: .now)
          if !remote, isActuallyPlaying, rebindEqualizerIfNeeded(tap, idleTime: idleTime) {
            return
          }
          let state: RadioEqualizerAvailability = remote || idleTime >= .seconds(3) ? .unavailable : tap.availability
          if equalizerAvailability != state {
            equalizerAvailability = state
          }
        }
      }
    }

    @available(iOS 27, *)
    private func rebindEqualizerIfNeeded(_ tap: RadioEqualizerTap, idleTime: Duration) -> Bool {
      // Some file-backed items never render the mix tap. Prefer a single, already
      // loaded audio track in that case. Live assets can expose no stable tracks.
      guard tap.trackID != nil || (idleTime >= .seconds(1) && tap.processedFrames == 0),
        let playerItem, case let .loaded(tracks) = playerItem.asset.status(of: .tracks)
      else { return false }
      let audio = tracks.filter { $0.mediaType == .audio }
      let track = audio.count == 1 ? audio.first : nil
      guard tap.trackID != track?.trackID else { return false }
      attachEqualizer(to: playerItem, track: track)
      return true
    }

    func detachEqualizer() {
      equalizerMonitor?.cancel()
      equalizerMonitor = nil
      if equalizerTap != nil {
        playerItem?.audioMix = nil
      }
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

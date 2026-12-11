//
//  RadioPlayer+Helpers.swift
//  RadioKit
//
//  Created by Leonid Frolov on 11.09.2024.
//

@preconcurrency import AVFoundation
@preconcurrency import MediaPlayer
@preconcurrency import Network

// MARK: - Player Lifecycle

extension RadioPlayer {
  func activateSystemIntegration() -> Bool {
    guard systemIntegrationIsActive == false else { return true }
    guard activateAudioSession() else { return false }

    let nowPlaying = NowPlaying()
    self.nowPlaying = nowPlaying
    nowPlaying.setRadioStation(station)
    nowPlaying.setPlaybackState(isPlaying: playback == .playing)
    nowPlaying.setArtwork(artwork?.image?.mediaItemArtwork)

    commandCenter = CommandCenter(
      playAction: { [weak self] in self?.handleRemotePlay() ?? false },
      pauseAction: { [weak self] in self?.handleRemotePause() ?? false },
      toggleAction: { [weak self] in self?.handleRemoteToggle() ?? false }
    )

    setupNetworkMonitor()
    #if os(iOS) || os(tvOS)
      setupInterruptionObserver()
    #endif

    systemIntegrationIsActive = true
    return true
  }

  func deactivateSystemIntegration() {
    guard systemIntegrationIsActive else { return }

    commandCenter?.invalidate()
    commandCenter = nil

    networkMonitor?.pathUpdateHandler = nil
    networkMonitor?.cancel()
    networkMonitor = nil

    #if os(iOS) || os(tvOS)
      if let interruptionObserver {
        NotificationCenter.default.removeObserver(interruptionObserver)
        self.interruptionObserver = nil
      }
    #endif

    nowPlaying?.clear()
    nowPlaying = nil
    deactivateAudioSession()
    systemIntegrationIsActive = false
  }

  func activateAudioSession() -> Bool {
    #if os(iOS) || os(tvOS)
      do {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
          .playback,
          mode: .default,
          policy: .longFormAudio
        )
        try audioSession.setActive(true)
        return true
      } catch {
        Log.error("Audio-session activation failed: \(error.localizedDescription)")
        return false
      }
    #else
      return true
    #endif
  }

  func deactivateAudioSession() {
    #if os(iOS) || os(tvOS)
      do {
        try AVAudioSession.sharedInstance().setActive(
          false,
          options: .notifyOthersOnDeactivation
        )
      } catch {
        Log.error("Audio-session deactivation failed: \(error.localizedDescription)")
      }
    #endif
  }

  func prepareCurrentCandidate() {
    guard let attempt = currentPlaybackAttempt else { return }
    resetObservers()
    itemGeneration &+= 1
    player.pause()
    let bufferingDeadline = ContinuousClock.now + Self.bufferingTimeout

    let candidate = attempt.candidate
    guard candidate.transport == .proxy else {
      configurePlayer(url: candidate.url, bufferingDeadline: bufferingDeadline)
      return
    }

    metadataDelegate?.cancel()
    metadataDelegate = nil
    playerItem = nil
    #if os(iOS)
      detachEqualizer()
    #endif
    player.replaceCurrentItem(with: nil)
    status = .buffering
    playback = .playing

    let generation = itemGeneration
    proxyProbe = Task { @MainActor [weak self] in
      do {
        let mimeType = try await ProxyContentType.resolve(at: candidate.url)
        guard let self, !Task.isCancelled, itemGeneration == generation else { return }
        proxyProbe = nil
        guard isPlaybackRequested, allowsPlaybackContinuation() else { return }
        configurePlayer(url: candidate.url, mimeType: mimeType, bufferingDeadline: bufferingDeadline)
      } catch {
        guard let self, !Task.isCancelled, itemGeneration == generation else { return }
        proxyProbe = nil
        advanceAfterStreamFailure()
      }
    }

    if attempt.number > 1, !didReportProxyFallback {
      didReportProxyFallback = true
      playbackFactHandler?(.proxyFallback(attempt))
    }
  }

  func configurePlayer(url: URL, mimeType: String? = nil, bufferingDeadline: ContinuousClock.Instant) {
    metadataDelegate?.cancel()

    let item: AVPlayerItem
    if let mimeType {
      let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: mimeType])
      item = AVPlayerItem(asset: asset)
    } else {
      item = AVPlayerItem(url: url)
    }
    let metadataOutput = AVPlayerItemMetadataOutput(identifiers: nil)
    let generation = itemGeneration
    let metadataDelegate = MetadataOutputDelegate { [weak self] rawMetadata in
      Task { @MainActor [weak self] in
        self?.receiveMetadata(rawMetadata, generation: generation)
      }
    }
    metadataOutput.setDelegate(metadataDelegate, queue: .main)
    item.add(metadataOutput)

    self.metadataDelegate = metadataDelegate
    playerItem = item
    #if os(iOS)
      attachEqualizer(to: item)
    #endif
    player.replaceCurrentItem(with: item)
    setupObservers()
    scheduleBufferingTimeout(until: bufferingDeadline)
    player.play()
  }

  func tearDownPlayer() {
    itemGeneration &+= 1
    isPlaybackRequested = false
    proxyProbe?.cancel()
    proxyProbe = nil
    metadataDelegate?.cancel()
    metadataDelegate = nil
    playerItem = nil
    #if os(iOS)
      detachEqualizer()
    #endif
    song = nil
    rawMetadata = nil
    playback = .paused
    player.replaceCurrentItem(with: nil)
    stopListening()
  }
}

// MARK: - Network

extension RadioPlayer {
  func setupNetworkMonitor() {
    guard networkMonitor == nil else { return }

    let monitor = NWPathMonitor()
    networkMonitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      let isSatisfied = path.status == .satisfied
      Task { @MainActor [weak self] in
        self?.handleNetworkUpdate(isSatisfied: isSatisfied)
      }
    }
    monitor.start(queue: .main)
  }

  func handleNetworkUpdate(isSatisfied: Bool) {
    network = isSatisfied ? .satisfied : .unsatisfied

    if isSatisfied {
      guard status == .networkLost, shouldResumeAfterNetworkRecovery else {
        return
      }

      guard !wasPlaybackActiveBeforeInterruption else { return }

      shouldResumeAfterNetworkRecovery = false
      startPlayback(continuation: .automatic)
      return
    }

    guard isPlaybackRequested else { return }
    shouldResumeAfterNetworkRecovery = true
    pause(keepingStatus: .networkLost, preservingRecoveryIntent: true)
  }
}

// MARK: - Audio Session Interruptions

#if os(iOS) || os(tvOS)
  extension RadioPlayer {
    func setupInterruptionObserver() {
      guard interruptionObserver == nil else { return }

      interruptionObserver = NotificationCenter.default.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: AVAudioSession.sharedInstance(),
        queue: .main
      ) { [weak self] notification in
        guard
          let userInfo = notification.userInfo,
          let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt
        else { return }

        let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt
        Task { @MainActor [weak self] in
          self?.handleInterruption(typeValue: typeValue, optionsValue: optionsValue)
        }
      }
    }

    func handleInterruption(typeValue: UInt, optionsValue: UInt?) {
      guard let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
        return
      }

      switch type {
      case .began:
        wasPlaybackActiveBeforeInterruption =
          wasPlaybackActiveBeforeInterruption || isPlaybackRequested || shouldResumeAfterNetworkRecovery
        cancelBufferingTimeout()
        if let proxyProbe {
          itemGeneration &+= 1
          proxyProbe.cancel()
          self.proxyProbe = nil
        }
        Log.debug("Audio-session interruption began")

      case .ended:
        guard wasPlaybackActiveBeforeInterruption else { return }
        let options = optionsValue.map(AVAudioSession.InterruptionOptions.init(rawValue:))
        let shouldResume =
          (isPlaybackRequested || shouldResumeAfterNetworkRecovery)
          && options?.contains(.shouldResume) == true
        wasPlaybackActiveBeforeInterruption = false

        if shouldResumeAfterNetworkRecovery {
          if !shouldResume || !allowsPlaybackContinuation() || !activateAudioSession() {
            pause(keepingStatus: nil, preservingRecoveryIntent: false)
          } else if network == .satisfied {
            handleNetworkUpdate(isSatisfied: true)
          }
          return
        }

        if shouldResume, allowsPlaybackContinuation(), activateAudioSession() {
          if playerItem?.status == .failed {
            advanceAfterStreamFailure()
          } else if playerItem != nil {
            scheduleBufferingTimeout()
            player.play()
          } else {
            prepareCurrentCandidate()
          }
        } else if isPlaybackRequested {
          pause(keepingStatus: nil, preservingRecoveryIntent: false)
        }

      @unknown default:
        break
      }
    }
  }
#endif

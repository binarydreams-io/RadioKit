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
    nowPlaying.setPlaybackState(isPlaying: isActuallyPlaying)
    observeNowPlayingArtwork()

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
    guard isPlaybackRequested, let attempt = currentPlaybackAttempt, discardCurrentItem() else { return }
    let bufferingDeadline = ContinuousClock.now + Self.bufferingTimeout

    let candidate = attempt.candidate
    guard candidate.transport == .proxy else {
      configurePlayer(url: candidate.url, bufferingDeadline: bufferingDeadline)
      return
    }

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

  private func configurePlayer(url: URL, mimeType: String? = nil, bufferingDeadline: ContinuousClock.Instant) {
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
      self?.receiveMetadata(rawMetadata, generation: generation)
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

  func tearDownPlayer() -> Bool {
    isPlaybackRequested = false
    playback = .paused
    return discardCurrentItem()
  }

  func scheduleForCurrentItem(
    at deadline: ContinuousClock.Instant,
    action: @escaping @MainActor (RadioPlayer) -> Void
  ) -> Task<Void, Never> {
    let generation = itemGeneration
    return Task { @MainActor [weak self] in
      guard await (try? Task.sleep(until: deadline, clock: .continuous)) != nil,
        let self, !Task.isCancelled, itemGeneration == generation else { return }
      action(self)
    }
  }

  func cancelItemWork() {
    resetObservers()
    proxyProbe?.cancel()
    proxyProbe = nil
    metadataDelegate?.cancel()
    metadataDelegate = nil
    #if os(iOS)
      detachEqualizer()
    #endif
  }

  /// Returns false if the host replaced the request while handling a final listening fact.
  private func discardCurrentItem() -> Bool {
    itemGeneration &+= 1
    let generation = itemGeneration
    itemEndedDuringInterruption = false
    cancelItemWork()
    player.pause()
    if playerItem != nil {
      player.replaceCurrentItem(with: nil)
      playerItem = nil
    }
    if song != nil {
      song = nil
    }
    if rawMetadata != nil {
      rawMetadata = nil
    }
    stopListening()
    return generation == itemGeneration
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

    guard isSatisfied else {
      suspendForNetworkLoss()
      return
    }

    guard shouldResumeAfterNetworkRecovery, !wasPlaybackActiveBeforeInterruption else { return }
    startPlayback(continuation: .automatic)
  }

  func suspendForNetworkLoss() {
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
        beginInterruption()
      case .ended:
        let options = optionsValue.map(AVAudioSession.InterruptionOptions.init(rawValue:))
        endInterruption(shouldResume: options?.contains(.shouldResume) == true)
      @unknown default:
        break
      }
    }

    private func beginInterruption() {
      guard hasCancellablePlaybackIntent, !wasPlaybackActiveBeforeInterruption else { return }
      wasPlaybackActiveBeforeInterruption = true
      cancelBufferingTimeout()
      if let proxyProbe {
        itemGeneration &+= 1
        proxyProbe.cancel()
        self.proxyProbe = nil
      }
      player.pause()
      stopListening()
    }

    private func endInterruption(shouldResume: Bool) {
      guard wasPlaybackActiveBeforeInterruption else { return }
      wasPlaybackActiveBeforeInterruption = false
      guard hasCancellablePlaybackIntent else { return }
      guard shouldResume, activateAudioSession() else {
        pause(keepingStatus: nil, preservingRecoveryIntent: false)
        return
      }
      if shouldResumeAfterNetworkRecovery {
        if network == .satisfied {
          startPlayback(continuation: .automatic)
        }
      } else if itemEndedDuringInterruption || playerItem?.status == .failed {
        advanceAfterStreamFailure()
      } else if allowsPlaybackContinuation() {
        if playerItem == nil {
          prepareCurrentCandidate()
        } else {
          scheduleBufferingTimeout()
          player.play()
        }
      }
    }
  }
#endif

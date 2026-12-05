//
//  RadioPlayer+Methods.swift
//  RadioKit
//
//  Created by Leonid Frolov on 11.09.2024.
//

extension RadioPlayer {
  private var hasCancellablePlaybackIntent: Bool {
    isPlaybackRequested || shouldResumeAfterNetworkRecovery
  }

  /// Starts playback of the selected station.
  public func play() {
    _ = startPlayback()
  }

  /// Pauses playback of the selected station.
  public func pause() {
    pause(reason: .user)
  }

  /// Pauses playback and reports the reason to the application.
  public func pause(reason: PlaybackPauseReason) {
    let attempt = currentPlaybackAttempt
    let shouldReport = reason == .application || (attempt != nil && isPlaybackRequested && listening.hasStarted)
    wasPlaybackActiveBeforeInterruption = false
    pause(keepingStatus: nil, preservingRecoveryIntent: false)
    if shouldReport {
      playbackFactHandler?(.paused(reason, attempt))
    }
  }

  /// Toggles the active playback intent.
  /// - Returns: `true` only when an active playback intent remains.
  @discardableResult
  public func togglePlayback() -> Bool {
    if isPlaybackRequested {
      pause()
      return false
    }

    return startPlayback()
  }
}

extension RadioPlayer {
  @discardableResult
  func startPlayback(continuation: PlaybackContinuation = .userRequest) -> Bool {
    guard station != nil, allowsPlaybackContinuation(continuation) else { return false }
    guard isPlaybackRequested == false else { return true }

    if chain?.isExhausted == true {
      chain?.reset()
      didReportProxyFallback = false
    }

    guard chain?.current != nil, activateSystemIntegration() else { return false }

    if continuation == .userRequest, listening.hasStarted, status != .streamFailed, status != .networkLost {
      resumeFactPending = true
    }
    isPlaybackRequested = true
    if network == .unsatisfied {
      handleNetworkUpdate(isSatisfied: false)
      return false
    }
    prepareCurrentCandidate()
    return true
  }

  func allowsPlaybackContinuation(_ continuation: PlaybackContinuation = .automatic) -> Bool {
    guard playbackContinuationHandler?(continuation) == false else { return true }
    if hasCancellablePlaybackIntent {
      pause(keepingStatus: nil, preservingRecoveryIntent: false)
    }
    return false
  }

  func pause(
    keepingStatus errorStatus: Status?,
    preservingRecoveryIntent: Bool
  ) {
    isPlaybackRequested = false
    if preservingRecoveryIntent == false {
      shouldResumeAfterNetworkRecovery = false
      resumeFactPending = false
    }

    player.pause()
    tearDownPlayer()
    resetObservers()
    status = errorStatus ?? (station == nil ? .noStation : .idle)
  }

  func handleRemotePlay() -> Bool {
    startPlayback()
  }

  func handleRemotePause() -> Bool {
    guard station != nil, hasCancellablePlaybackIntent else { return false }
    pause()
    return true
  }

  func handleRemoteToggle() -> Bool {
    guard station != nil else { return false }

    if hasCancellablePlaybackIntent {
      pause()
      return true
    }

    return startPlayback()
  }
}

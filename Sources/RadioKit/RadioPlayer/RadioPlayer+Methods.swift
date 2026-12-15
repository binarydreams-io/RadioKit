//
//  RadioPlayer+Methods.swift
//  RadioKit
//
//  Created by Leonid Frolov on 11.09.2024.
//

extension RadioPlayer {
  var hasCancellablePlaybackIntent: Bool {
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
    guard pause(keepingStatus: nil, preservingRecoveryIntent: false) else { return }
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
    guard station != nil else { return false }
    if isPlaybackRequested {
      return true
    }
    guard !wasPlaybackActiveBeforeInterruption, allowsPlaybackContinuation(continuation) else { return false }

    if chain?.isExhausted == true {
      chain?.reset()
      didReportProxyFallback = false
    }

    guard chain?.current != nil, activateSystemIntegration() else {
      if shouldResumeAfterNetworkRecovery {
        pause(keepingStatus: nil, preservingRecoveryIntent: false)
      }
      return false
    }

    if continuation == .userRequest, listening.hasStarted, status != .streamFailed, status != .networkLost {
      resumeFactPending = true
    }
    shouldResumeAfterNetworkRecovery = false
    isPlaybackRequested = true
    if network == .unsatisfied {
      suspendForNetworkLoss()
      return false
    }
    prepareCurrentCandidate()
    return true
  }

  func allowsPlaybackContinuation(_ continuation: PlaybackContinuation = .automatic) -> Bool {
    let generation = itemGeneration
    // Reentrant Play for this request must wait for the original decision.
    guard pendingApprovalGeneration != generation else { return false }
    guard let playbackContinuationHandler else { return true }
    pendingApprovalGeneration = generation
    let approved = playbackContinuationHandler(continuation)
    pendingApprovalGeneration = nil
    // The host can pause, select a station, or start a new request synchronously.
    guard itemGeneration == generation else { return false }
    if approved {
      return true
    }
    if hasCancellablePlaybackIntent {
      pause(keepingStatus: nil, preservingRecoveryIntent: false)
    }
    return false
  }

  @discardableResult
  func pause(
    keepingStatus errorStatus: Status?,
    preservingRecoveryIntent: Bool
  ) -> Bool {
    if preservingRecoveryIntent == false {
      shouldResumeAfterNetworkRecovery = false
      resumeFactPending = false
    }

    status = errorStatus ?? (station == nil ? .noStation : .idle)
    return tearDownPlayer()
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

//
//  RadioPlayer+KVO.swift
//  RadioKit
//
//  Created by Leonid Frolov on 11.09.2024.
//

@preconcurrency import AVFoundation

// MARK: - Key-Value Handlers

extension RadioPlayer {
  fileprivate func handleTimeControlStatusUpdate(
    rawValue: Int,
    waitingReason: String?,
    generation: UInt64
  ) {
    guard generation == itemGeneration,
          let timeControlStatus = AVPlayer.TimeControlStatus(rawValue: rawValue) else { return }
    guard !wasPlaybackActiveBeforeInterruption || timeControlStatus == .paused else { return }

    switch timeControlStatus {
    case .waitingToPlayAtSpecifiedRate:
      stopListening()
      if let waitingReason {
        Log.debug("Player is waiting to play: \(waitingReason)")
      }

      if network == .unsatisfied {
        shouldResumeAfterNetworkRecovery = isPlaybackRequested
        pause(keepingStatus: .networkLost, preservingRecoveryIntent: true)
      } else {
        status = .buffering
        playback = .playing
        scheduleBufferingTimeout()
      }

    case .playing:
      guard allowsPlaybackContinuation() else { return }
      cancelBufferingTimeout()
      status = .playbackLikelyToKeepUp
      playback = .playing
      beginListening()

    case .paused:
      playback = .paused
      stopListening()

    @unknown default:
      break
    }
  }

  fileprivate func handlePlayerStatusUpdate(rawValue: Int, generation: UInt64) {
    guard generation == itemGeneration, let itemStatus = AVPlayerItem.Status(rawValue: rawValue) else { return }

    switch itemStatus {
    case .readyToPlay:
      if !isActuallyPlaying {
        status = .readyToPlay
      }
    case .failed:
      advanceAfterStreamFailure()
    case .unknown:
      break
    @unknown default:
      break
    }
  }
}

// MARK: - Stream Fallback

extension RadioPlayer {
  static let bufferingTimeout: Duration = .seconds(15)

  func scheduleBufferingTimeout(until deadline: ContinuousClock.Instant? = nil) {
    guard bufferingTask == nil, !wasPlaybackActiveBeforeInterruption else { return }
    let deadline = deadline ?? .now + Self.bufferingTimeout
    let generation = itemGeneration
    bufferingTask = Task { @MainActor [weak self] in
      guard await (try? Task.sleep(until: deadline, clock: .continuous)) != nil,
            let self, !Task.isCancelled, itemGeneration == generation else { return }
      bufferingTask = nil
      if player.timeControlStatus != .playing {
        advanceAfterStreamFailure()
      }
    }
  }

  func cancelBufferingTimeout() {
    bufferingTask?.cancel()
    bufferingTask = nil
  }

  func advanceAfterStreamFailure() {
    guard !wasPlaybackActiveBeforeInterruption, isPlaybackRequested, allowsPlaybackContinuation() else { return }
    if network == .unsatisfied {
      shouldResumeAfterNetworkRecovery = isPlaybackRequested
      pause(keepingStatus: .networkLost, preservingRecoveryIntent: true)
      return
    }

    guard let failed = currentPlaybackAttempt else { return }
    let generation = itemGeneration
    stopListening()
    eventHandler?(.streamFailed(failed.candidate))
    playbackFactHandler?(.streamFailed(failed))
    guard itemGeneration == generation, isPlaybackRequested, !wasPlaybackActiveBeforeInterruption else { return }

    guard chain?.advance() != nil else {
      pause(keepingStatus: .streamFailed, preservingRecoveryIntent: false)
      eventHandler?(.stationExhausted(streamsTried: failed.number))
      playbackFactHandler?(.stationExhausted(failed, streamsTried: failed.number))
      return
    }

    prepareCurrentCandidate()
  }
}

// MARK: - Key-Value Observers

extension RadioPlayer {
  func setupObservers() {
    resetObservers()
    let generation = itemGeneration

    timeControlStatusObserver = player.observe(
      \.timeControlStatus,
      options: [.new, .initial]
    ) { [weak self] player, _ in
      let rawValue = player.timeControlStatus.rawValue
      let waitingReason = player.reasonForWaitingToPlay?.rawValue
      Task { @MainActor [weak self] in
        self?.handleTimeControlStatusUpdate(
          rawValue: rawValue,
          waitingReason: waitingReason,
          generation: generation
        )
      }
    }

    statusObserver = playerItem?.observe(
      \.status,
      options: [.new, .initial]
    ) { [weak self] item, _ in
      let rawValue = item.status.rawValue
      Task { @MainActor [weak self] in
        self?.handlePlayerStatusUpdate(rawValue: rawValue, generation: generation)
      }
    }
  }

  func resetObservers() {
    cancelBufferingTimeout()
    timeControlStatusObserver?.invalidate()
    timeControlStatusObserver = nil
    statusObserver?.invalidate()
    statusObserver = nil
  }
}

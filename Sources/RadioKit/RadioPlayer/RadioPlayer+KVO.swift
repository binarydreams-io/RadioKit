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
      guard generation == itemGeneration else { return }
      if let waitingReason {
        Log.debug("Player is waiting to play: \(waitingReason)")
      }

      if network == .unsatisfied {
        suspendForNetworkLoss()
      } else {
        status = .buffering
        playback = .playing
        scheduleBufferingTimeout()
      }

    case .playing:
      guard isPlaybackRequested, playerItem != nil, allowsPlaybackContinuation() else { return }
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
    bufferingTask = scheduleForCurrentItem(at: deadline) { radio in
      radio.bufferingTask = nil
      if radio.player.timeControlStatus != .playing {
        radio.advanceAfterStreamFailure()
      }
    }
  }

  func cancelBufferingTimeout() {
    bufferingTask?.cancel()
    bufferingTask = nil
  }

  func advanceAfterStreamFailure() {
    guard !wasPlaybackActiveBeforeInterruption, isPlaybackRequested else { return }
    if network == .unsatisfied {
      suspendForNetworkLoss()
      return
    }

    guard allowsPlaybackContinuation(), let failed = currentPlaybackAttempt else { return }
    let generation = itemGeneration
    stopListening()
    guard itemGeneration == generation else { return }
    report(.streamFailed(failed.candidate), fact: .streamFailed(failed))
    guard itemGeneration == generation, isPlaybackRequested, !wasPlaybackActiveBeforeInterruption else { return }

    guard chain?.advance() != nil else {
      pause(keepingStatus: .streamFailed, preservingRecoveryIntent: false)
      report(.stationExhausted(streamsTried: failed.number), fact: .stationExhausted(failed, streamsTried: failed.number))
      return
    }

    prepareCurrentCandidate()
  }

  private func report(_ event: PlaybackEvent, fact: PlaybackFact) {
    let generation = itemGeneration
    eventHandler?(event)
    guard itemGeneration == generation else { return }
    playbackFactHandler?(fact)
  }
}

// MARK: - Key-Value Observers

extension RadioPlayer {
  func setupObservers() {
    resetObservers()
    guard let playerItem else { return }
    let generation = itemGeneration

    // A live stream can finish with a ready item and a paused player.
    // A failure notification and a status change can describe the same item.
    itemEndObservers = [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification].map { name in
      NotificationCenter.default.addObserver(forName: name, object: playerItem, queue: nil) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, itemGeneration == generation, isPlaybackRequested else { return }
          if wasPlaybackActiveBeforeInterruption {
            itemEndedDuringInterruption = true
          } else {
            advanceAfterStreamFailure()
          }
        }
      }
    }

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

    statusObserver = playerItem.observe(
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
    for observer in itemEndObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    itemEndObservers.removeAll()
    timeControlStatusObserver?.invalidate()
    timeControlStatusObserver = nil
    statusObserver?.invalidate()
    statusObserver = nil
  }
}

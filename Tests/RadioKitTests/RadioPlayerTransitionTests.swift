import AVFoundation
import Foundation
import Observation
import Testing

@testable import RadioKit

@MainActor
@Suite(.serialized)
struct RadioPlayerTransitionTests {
  private func makePlayer(withFallback: Bool = false) -> RadioPlayer {
    let player = RadioPlayer()
    let url = URL(fileURLWithPath: "/dev/null")
    var candidates = [RadioStreamCandidate(url: url)]
    if withFallback {
      candidates.append(RadioStreamCandidate(url: url, transport: .proxy))
    }
    player.station = RadioStation(id: UUID(), name: "First", streamURL: url, streams: candidates)
    player.isPlaybackRequested = true
    return player
  }

  private func observeItem(on player: RadioPlayer) -> AVPlayerItem {
    let item = AVPlayerItem(asset: AVMutableComposition())
    player.playerItem = item
    player.setupObservers()
    return item
  }

  @Test func aRealItemEndStartsTheNextStreamWithoutAnotherPlayCommand() async throws {
    let player = RadioPlayer()
    let directory = FileManager.default.temporaryDirectory
    let intro = directory.appendingPathComponent("\(UUID().uuidString).wav")
    let live = directory.appendingPathComponent("\(UUID().uuidString).wav")
    defer {
      player.station = nil
      try? FileManager.default.removeItem(at: intro)
      try? FileManager.default.removeItem(at: live)
    }
    try writeSilentWAV(to: intro, seconds: 1)
    try writeSilentWAV(to: live)
    let first = RadioStreamCandidate(url: intro)
    let second = RadioStreamCandidate(url: live)
    player.station = RadioStation(id: UUID(), name: "Local", streams: [first, second])
    let initial = try #require(player.currentPlaybackAttempt)
    var facts = [RadioPlayer.PlaybackFact]()
    player.playbackFactHandler = { facts.append($0) }
    player.isPlaybackRequested = true
    player.prepareCurrentCandidate()
    let previous = try #require(player.playerItem)

    try await waitForChange(within: .seconds(10)) {
      player.currentPlaybackAttempt?.number == 2 && player.isActuallyPlaying
    }
    #expect(facts == [.started(initial), .streamFailed(initial)])
    #expect(player.playerItem !== previous)
    #expect(player.currentPlaybackAttempt?.candidate == second)
    #expect(player.playbackSelectionID == initial.selectionID)
    #expect(player.hasPlaybackIntent)
  }

  @Test(arguments: [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification])
  func endOfCurrentItemExhaustsSingleStreamOnce(notification: Notification.Name) async throws {
    let player = makePlayer()
    defer { player.station = nil }
    let item = observeItem(on: player)
    let attempt = try #require(player.currentPlaybackAttempt)
    var events = [RadioPlayer.PlaybackFact]()
    player.playbackFactHandler = { events.append($0) }

    NotificationCenter.default.post(name: notification, object: item)
    NotificationCenter.default.post(name: notification, object: item)

    try await waitForChange { !player.hasPlaybackIntent }
    #expect(events == [.streamFailed(attempt), .stationExhausted(attempt, streamsTried: 1)])
    #expect(player.status == .streamFailed)
    #expect(player.playerItem == nil)
    #expect(player.currentPlaybackAttempt == nil)

    player.systemIntegrationIsActive = true
    player.play()
    #expect(player.currentPlaybackAttempt == attempt)
    #expect(player.playerItem !== item)
    #expect(player.hasPlaybackIntent)
  }

  @Test func endOfReplacedItemCannotConsumeTheNewSelection() async throws {
    let player = makePlayer()
    let item = observeItem(on: player)
    NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
    player.station = RadioStation(id: UUID(), name: "Next", streamURL: URL(fileURLWithPath: "/dev/null"))
    player.isPlaybackRequested = true
    defer { player.station = nil }
    player.playback = .playing
    let next = observeItem(on: player)
    var events = [RadioPlayer.PlaybackEvent]()
    player.eventHandler = { events.append($0) }
    NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
    // Wait for the new item's initial KVO delivery before finishing it.
    try await waitForChange { player.playback == .paused }
    #expect(events.isEmpty)
    #expect(player.playerItem === next)
    #expect(player.hasPlaybackIntent)
    NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: next)
    try await waitForChange { !player.hasPlaybackIntent }
    #expect(events.count == 2)
  }

  @Test func endWhileOfflinePreservesTheCurrentAttempt() async throws {
    let player = makePlayer(withFallback: true)
    defer { player.station = nil }
    let item = observeItem(on: player)
    let attempt = try #require(player.currentPlaybackAttempt)
    player.network = .unsatisfied
    NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
    try await waitForChange { player.status == .networkLost }
    #expect(player.currentPlaybackAttempt == attempt)
    #expect(player.shouldResumeAfterNetworkRecovery)
    player.pause()
    player.handleNetworkUpdate(isSatisfied: true)
    #expect(!player.hasPlaybackIntent)
    #expect(player.status == .idle)
  }

  @Test func failoverClearsOldSongAndNotifiesAttemptObservers() async throws {
    let player = makePlayer(withFallback: true)
    defer { player.station = nil }
    let first = try #require(player.currentPlaybackAttempt)
    let generation = player.itemGeneration
    player.receiveMetadata("Artist - Previous", generation: generation)
    let song = try #require(player.song)
    song.cancelMetadataTask()
    await confirmation("Attempt changes even if the UI only observes the attempt") { changed in
      withObservationTracking {
        _ = player.currentPlaybackAttempt
      } onChange: {
        changed()
      }
      player.advanceAfterStreamFailure()
    }
    player.receiveMetadata("Artist - Late", generation: generation)
    #expect(player.currentPlaybackAttempt?.selectionID == first.selectionID)
    #expect(player.currentPlaybackAttempt?.number == 2)
    #expect(player.song == nil)
    #expect(player.rawMetadata == nil)
  }

  @Test func repeatedPlayDoesNotRecheckPolicyOrCancelPendingPlayback() {
    let player = makePlayer()
    defer { player.station = nil }
    player.playbackContinuationHandler = { _ in false }
    player.play()
    #expect(player.hasPlaybackIntent)
    #expect(player.handleRemotePlay())
  }

  @Test func playInsidePendingApprovalCannotBypassTheDecision() {
    let player = makePlayer()
    defer { player.station = nil }
    player.pause()
    player.systemIntegrationIsActive = true
    var checks = 0
    player.playbackContinuationHandler = { [weak player] _ in
      checks += 1
      if checks == 1 {
        player?.play()
        return false
      }
      return true
    }
    player.play()
    #expect(checks == 1)
    #expect(!player.hasPlaybackIntent)
    #expect(player.playerItem == nil)
    player.play()
    #expect(checks == 2)
    #expect(player.hasPlaybackIntent)
  }

  @Test func deniedRecoveryClearsOfflineStatusAndPendingResume() {
    let player = makePlayer()
    defer { player.station = nil }
    player.resumeFactPending = true
    player.handleNetworkUpdate(isSatisfied: false)
    player.playbackContinuationHandler = { $0 == .userRequest }
    player.handleNetworkUpdate(isSatisfied: true)
    #expect(player.status == .idle)
    #expect(player.network == .satisfied)
    #expect(!player.resumeFactPending)
    #expect(!player.shouldResumeAfterNetworkRecovery)
    #expect(!player.hasPlaybackIntent)
  }

  @Test(arguments: [true, false])
  func oldContinuationCannotAffectNewSelection(approved: Bool) {
    let player = makePlayer()
    defer { player.station = nil }
    let next = RadioStation(id: UUID(), name: "Next", streamURL: URL(fileURLWithPath: "/dev/null"))
    player.systemIntegrationIsActive = true
    var events = [RadioPlayer.PlaybackEvent]()
    player.eventHandler = { events.append($0) }
    player.playbackContinuationHandler = { [weak player] reason in
      guard reason == .automatic else { return true }
      player?.station = next
      player?.play()
      return approved
    }
    player.advanceAfterStreamFailure()
    #expect(player.station == next)
    #expect(player.hasPlaybackIntent)
    #expect(player.playerItem != nil)
    #expect(events.isEmpty)
  }

  @Test func selectionChangedByStartPolicyDoesNotStartUnrequestedStation() {
    let player = makePlayer()
    player.pause()
    defer { player.station = nil }
    let next = RadioStation(id: UUID(), name: "Next", streamURL: URL(fileURLWithPath: "/dev/null"))
    player.systemIntegrationIsActive = true
    player.playbackContinuationHandler = { [weak player] _ in
      player?.station = next
      return true
    }
    player.play()
    #expect(player.station == next)
    #expect(!player.hasPlaybackIntent)
    #expect(player.playerItem == nil)
  }
}

extension RadioPlayerTransitionTests {
  @Test func pauseCannotPublishOldFactToANewHandler() {
    let player = makePlayer()
    defer { player.station = nil }
    var facts = [RadioPlayer.PlaybackFact]()
    _ = player.listening.begin(at: .now - .seconds(31))
    player.playbackFactHandler = { [weak player] fact in
      if case .listened30Seconds = fact {
        player?.station = RadioStation(id: UUID(), name: "After", streamURL: URL(fileURLWithPath: "/dev/null"))
        player?.playbackFactHandler = { facts.append($0) }
      }
    }
    player.pause()
    #expect(player.station?.name == "After")
    #expect(facts.isEmpty)
  }

  @Test func selectionChangedByMilestoneOwnsTheNewPlaybackRequest() {
    let player = makePlayer()
    defer { player.station = nil }
    player.systemIntegrationIsActive = true
    let next = RadioStation(id: UUID(), name: "Next", streamURL: URL(fileURLWithPath: "/dev/null"))
    let replacement = RadioStation(id: UUID(), name: "Replacement", streamURL: URL(fileURLWithPath: "/tmp/radiokit-test-replacement.mp3"))
    _ = player.listening.begin(at: .now - .seconds(31))
    player.playbackFactHandler = { [weak player] fact in
      if case .listened30Seconds = fact {
        player?.station = replacement
        player?.play()
      }
    }
    player.station = next
    #expect(player.station == replacement)
    #expect(player.currentPlaybackAttempt?.stationID == replacement.id)
    #expect(player.hasPlaybackIntent)
    #expect((player.playerItem?.asset as? AVURLAsset)?.url == player.station?.streamURL)
  }

  @Test func releasingPlayerCancelsPendingWork() throws {
    var player: RadioPlayer? = makePlayer()
    weak let released = player
    player?.playerItem = AVPlayerItem(asset: AVMutableComposition())
    player?.setupObservers()
    player?.scheduleBufferingTimeout()
    let timeout = try #require(player?.bufferingTask)
    player?.beginListening()
    let milestone = try #require(player?.listeningTask)
    player = nil
    #expect(released == nil)
    #expect(timeout.isCancelled)
    #expect(milestone.isCancelled)
  }
}

extension RadioPlayerTransitionTests {
  @Test func changingStationDuringLastListeningFactDiscardsOldNetworkError() {
    let player = makePlayer()
    defer { player.station = nil }
    let next = RadioStation(id: UUID(), name: "After", streamURL: URL(fileURLWithPath: "/dev/null"))
    _ = player.listening.begin(at: .now - .seconds(31))
    player.playbackFactHandler = { [weak player] fact in
      if case .listened30Seconds = fact {
        player?.station = next
      }
    }
    player.handleNetworkUpdate(isSatisfied: false)
    #expect(player.station == next)
    #expect(player.status == .idle)
    #expect(!player.shouldResumeAfterNetworkRecovery)
  }

  @Test func timeAlreadyListenedSchedulesOneMilestoneForCurrentSelection() async throws {
    let player = makePlayer()
    defer { player.station = nil }
    let attempt = try #require(player.currentPlaybackAttempt)
    var events = [RadioPlayer.PlaybackFact]()
    player.playbackFactHandler = { events.append($0) }
    let now = ContinuousClock.now
    _ = player.listening.begin(at: now - .seconds(30))
    player.listening.stop(at: now)
    player.beginListening()
    let milestone = try #require(player.listeningTask)
    await milestone.value
    player.stopListening()
    player.beginListening()
    #expect(events == [.listened30Seconds(attempt)])
    #expect(player.listeningTask == nil)
  }

  @Test func exhaustedEventCannotEmitFactsToNewStationHandler() {
    let player = makePlayer()
    defer { player.station = nil }
    var facts = [RadioPlayer.PlaybackFact]()
    player.eventHandler = { [weak player] event in
      if case .stationExhausted = event {
        player?.station = RadioStation(id: UUID(), name: "After", streamURL: URL(fileURLWithPath: "/dev/null"))
        player?.playbackFactHandler = { facts.append($0) }
      }
    }
    player.advanceAfterStreamFailure()
    #expect(player.station?.name == "After")
    #expect(facts.isEmpty)
  }
}

#if os(iOS) || os(tvOS)
  extension RadioPlayerTransitionTests {
    @Test func repeatedPlayDuringDeferredRecoveryWaitsForInterruptionEnd() {
      let player = makePlayer()
      defer { player.station = nil }
      player.systemIntegrationIsActive = true
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      player.handleNetworkUpdate(isSatisfied: false)
      player.handleNetworkUpdate(isSatisfied: true)
      var approvals = [RadioPlayer.PlaybackContinuation]()
      player.playbackContinuationHandler = {
        approvals.append($0)
        return true
      }
      player.play()
      #expect(player.playerItem == nil)
      #expect(approvals.isEmpty)
      #expect(player.shouldResumeAfterNetworkRecovery)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.ended.rawValue, optionsValue: 0)
      #expect(player.playerItem == nil)
      #expect(!player.hasPlaybackIntent)
      #expect(!player.shouldResumeAfterNetworkRecovery)
    }

    @Test func recoveryAfterInterruptionChecksPermissionOnce() {
      let player = makePlayer()
      defer { player.station = nil }
      player.systemIntegrationIsActive = true
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      player.handleNetworkUpdate(isSatisfied: false)
      player.handleNetworkUpdate(isSatisfied: true)
      var approvals = [RadioPlayer.PlaybackContinuation]()
      player.playbackContinuationHandler = {
        approvals.append($0)
        return true
      }
      player.handleInterruption(
        typeValue: AVAudioSession.InterruptionType.ended.rawValue,
        optionsValue: AVAudioSession.InterruptionOptions.shouldResume.rawValue
      )
      #expect(approvals == [.automatic])
      #expect(player.hasPlaybackIntent)
      #expect(!player.shouldResumeAfterNetworkRecovery)
    }

    @Test(arguments: [true, false])
    func endDuringInterruptionWaitsForPermissionToAdvance(shouldResume: Bool) async throws {
      let player = makePlayer(withFallback: true)
      defer { player.station = nil }
      let item = observeItem(on: player)
      let attempt = try #require(player.currentPlaybackAttempt)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
      try await waitForChange { player.itemEndedDuringInterruption }
      #expect(player.currentPlaybackAttempt == attempt)
      #expect(player.proxyProbe == nil)
      player.handleInterruption(
        typeValue: AVAudioSession.InterruptionType.ended.rawValue,
        optionsValue: shouldResume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0
      )
      #expect(player.hasPlaybackIntent == shouldResume)
      #expect((player.proxyProbe != nil) == shouldResume)
      #expect(player.currentPlaybackAttempt?.number == (shouldResume ? 2 : 1))
    }
  }
#endif

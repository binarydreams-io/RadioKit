import Foundation
import MediaPlayer
import Testing
#if os(iOS) || os(tvOS)
  import AVFoundation
#endif

enum PendingRecoveryCommand: CaseIterable {
  case remotePause
  case remoteToggle

  var expectedResult: Bool {
    switch self {
    case .remotePause, .remoteToggle: true
    }
  }
}

@testable import RadioKit

struct RadioPlayerTests {
  #if os(iOS) || os(tvOS)
    @Test @MainActor func interruptionParksAndResumesProxyProbe() async throws {
      let player = RadioPlayer()
      let url = try #require(URL(string: "https://proxy.radiotuna.app/stream?slug=fip"))
      let candidate = RadioStreamCandidate(url: url, transport: .proxy)
      player.station = RadioStation(id: UUID(), name: "FIP", streamURL: url, streams: [candidate])
      defer { player.station = nil }
      player.isPlaybackRequested = true
      player.prepareCurrentCandidate()
      let attempt = try #require(player.currentPlaybackAttempt)
      let probe = try #require(player.proxyProbe)
      let generation = player.itemGeneration

      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      #expect(probe.isCancelled)
      #expect(player.proxyProbe == nil)
      #expect(player.itemGeneration != generation)
      await probe.value
      #expect(player.playerItem == nil)
      #expect(player.currentPlaybackAttempt == attempt)

      player.handleInterruption(
        typeValue: AVAudioSession.InterruptionType.ended.rawValue,
        optionsValue: AVAudioSession.InterruptionOptions.shouldResume.rawValue
      )
      #expect(player.proxyProbe != nil)
      #expect(player.currentPlaybackAttempt == attempt)
      let resumed = try #require(player.proxyProbe)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.ended.rawValue, optionsValue: 0)
      #expect(!resumed.isCancelled)

      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.ended.rawValue, optionsValue: 0)
      #expect(player.proxyProbe == nil)
      #expect(!player.hasPlaybackIntent)
      #expect(player.currentPlaybackAttempt == attempt)

      player.isPlaybackRequested = true
      player.prepareCurrentCandidate()
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      player.pause()
      player.handleInterruption(
        typeValue: AVAudioSession.InterruptionType.ended.rawValue,
        optionsValue: AVAudioSession.InterruptionOptions.shouldResume.rawValue
      )
      #expect(player.proxyProbe == nil)
      #expect(!player.hasPlaybackIntent)
    }

    @Test(arguments: [true, false], [true, false])
    @MainActor func interruptionDefersNetworkRecovery(recoveryFirst: Bool, shouldResume: Bool) throws {
      let player = RadioPlayer()
      let url = try #require(URL(string: "https://proxy.radiotuna.app/stream?slug=fip"))
      let candidate = RadioStreamCandidate(url: url, transport: .proxy)
      player.station = RadioStation(id: UUID(), name: "FIP", streamURL: url, streams: [candidate])
      defer { player.station = nil }
      player.isPlaybackRequested = true
      player.prepareCurrentCandidate()
      let attempt = try #require(player.currentPlaybackAttempt)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      player.handleNetworkUpdate(isSatisfied: false)
      if recoveryFirst {
        player.handleNetworkUpdate(isSatisfied: true)
        #expect(player.proxyProbe == nil)
      }
      player.handleInterruption(
        typeValue: AVAudioSession.InterruptionType.ended.rawValue,
        optionsValue: shouldResume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0
      )
      if !recoveryFirst {
        #expect(player.proxyProbe == nil)
        player.handleNetworkUpdate(isSatisfied: true)
      }
      #expect((player.proxyProbe != nil) == shouldResume)
      #expect(player.currentPlaybackAttempt == attempt)
      #expect(!player.shouldResumeAfterNetworkRecovery)
    }

    @Test @MainActor func interruptionDenialClearsDirectPlaybackIntent() throws {
      let player = RadioPlayer()
      let url = try #require(URL(string: "https://icecast.radiofrance.fr/fip-hifi.aac"))
      player.station = RadioStation(id: UUID(), name: "FIP", streamURL: url)
      defer { player.station = nil }
      player.isPlaybackRequested = true
      player.prepareCurrentCandidate()
      #expect(player.playerItem != nil)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.ended.rawValue, optionsValue: 0)
      #expect(!player.hasPlaybackIntent)
      #expect(player.playerItem == nil)
      player.handleNetworkUpdate(isSatisfied: false)
      player.handleNetworkUpdate(isSatisfied: true)
      #expect(!player.hasPlaybackIntent)
      #expect(player.startPlayback())
      #expect(player.playerItem != nil)
    }

    @Test(arguments: [0, 1, 2])
    @MainActor func interruptionDefersFailedDirectItem(outcome: Int) async throws {
      let player = RadioPlayer()
      let direct = RadioStreamCandidate(url: URL(fileURLWithPath: "/dev/null"))
      let proxy = RadioStreamCandidate(
        url: try #require(URL(string: "https://proxy.radiotuna.app/stream?slug=fip")), transport: .proxy
      )
      player.station = RadioStation(id: UUID(), name: "FIP", streamURL: direct.url, streams: [direct, proxy])
      defer { player.station = nil }
      player.isPlaybackRequested = true
      player.prepareCurrentCandidate()
      let item = try #require(player.playerItem)
      let attempt = try #require(player.currentPlaybackAttempt)
      player.handleInterruption(typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil)

      for _ in 0 ..< 100 where item.status != .failed {
        try await Task.sleep(for: .milliseconds(100))
      }
      #expect(item.status == .failed)
      try await Task.sleep(for: .milliseconds(200))
      #expect(player.currentPlaybackAttempt == attempt)
      #expect(player.proxyProbe == nil)
      if outcome == 2 {
        player.pause()
      }
      player.handleInterruption(
        typeValue: AVAudioSession.InterruptionType.ended.rawValue,
        optionsValue: outcome == 1 ? 0 : AVAudioSession.InterruptionOptions.shouldResume.rawValue
      )
      if outcome == 0 {
        #expect(player.currentPlaybackAttempt?.candidate == proxy)
        #expect(player.proxyProbe != nil)
      } else {
        #expect(player.currentPlaybackAttempt == attempt)
        #expect(player.proxyProbe == nil)
        #expect(!player.hasPlaybackIntent)
      }
    }
  #endif
  @Test(
    "Volume normalization",
    arguments: [
      (Float.nan, Float(0)),
      (-Float.infinity, Float(0)),
      (Float(-0.5), Float(0)),
      (Float(0.5), Float(0.5)),
      (Float(1.5), Float(1)),
      (Float.infinity, Float(1)),
    ]
  )
  @MainActor
  func normalizesVolume(value: Float, expected: Float) {
    #expect(RadioPlayer.normalizedVolume(value) == expected)
  }

  @Test @MainActor func proxyOnlyPlaybackWaitsForNetworkRecovery() throws {
    let player = RadioPlayer()
    let url = try #require(URL(string: "https://proxy.radiotuna.app/stream?slug=fip"))
    player.station = RadioStation(
      id: UUID(),
      name: "FIP",
      streamURL: url,
      streams: [RadioStreamCandidate(url: url, transport: .proxy)]
    )
    defer { player.station = nil }
    player.network = .unsatisfied
    let selectionID = player.playbackSelectionID

    #expect(!player.startPlayback())
    #expect(player.status == .networkLost)
    #expect(player.shouldResumeAfterNetworkRecovery)
    #expect(player.proxyProbe == nil)

    player.handleNetworkUpdate(isSatisfied: true)

    #expect(player.status == .buffering)
    #expect(player.proxyProbe != nil)
    #expect(player.playbackSelectionID == selectionID)
    player.pause()
    #expect(player.proxyProbe == nil)
  }

  @Test(arguments: PendingRecoveryCommand.allCases)
  @MainActor
  func playbackCommandsCancelPendingNetworkRecovery(command: PendingRecoveryCommand) throws {
    let player = RadioPlayer()
    let url = try #require(URL(string: "https://proxy.radiotuna.app/stream?slug=fip"))
    let id = try #require(UUID(uuidString: "562DF7BE-E482-4139-929A-A3104807F05F"))
    player.station = RadioStation(id: id, name: "FIP", streamURL: url)
    defer { player.station = nil }
    player.isPlaybackRequested = true
    player.handleNetworkUpdate(isSatisfied: false)

    let result: Bool
    switch command {
    case .remotePause:
      result = player.handleRemotePause()
    case .remoteToggle:
      result = player.handleRemoteToggle()
    }

    #expect(result == command.expectedResult)
    #expect(!player.shouldResumeAfterNetworkRecovery)
    player.handleNetworkUpdate(isSatisfied: true)
    #expect(!player.hasPlaybackIntent)
    #expect(player.proxyProbe == nil)
  }

  @Test @MainActor func publicTogglePreservesPendingNetworkRecovery() throws {
    let player = RadioPlayer()
    let url = try #require(URL(string: "https://proxy.radiotuna.app/stream?slug=fip"))
    let id = try #require(UUID(uuidString: "562DF7BE-E482-4139-929A-A3104807F05F"))
    player.station = RadioStation(id: id, name: "FIP", streamURL: url)
    defer { player.station = nil }
    player.isPlaybackRequested = true
    player.handleNetworkUpdate(isSatisfied: false)
    player.systemIntegrationIsActive = true

    #expect(!player.togglePlayback())
    #expect(player.shouldResumeAfterNetworkRecovery)
    #expect(player.status == .networkLost)
  }

  @Test @MainActor func bufferingDeadlineAdvancesToProxyAndPauseCancelsItsProbe() async throws {
    let player = RadioPlayer()
    let direct = RadioStreamCandidate(url: try #require(URL(string: "https://icecast.radiofrance.fr/fip-hifi.aac")))
    let proxy = RadioStreamCandidate(
      url: try #require(URL(string: "https://proxy.radiotuna.app/stream?slug=fip")),
      transport: .proxy
    )
    player.station = RadioStation(id: UUID(), name: "FIP", streamURL: direct.url, streams: [direct, proxy])
    defer { player.station = nil }
    player.isPlaybackRequested = true
    let initialAttempt = try #require(player.currentPlaybackAttempt)
    var facts = [RadioPlayer.PlaybackFact]()
    player.playbackFactHandler = { facts.append($0) }

    player.scheduleBufferingTimeout(until: .now)
    let buffering = try #require(player.bufferingTask)
    await buffering.value

    let fallbackAttempt = try #require(player.currentPlaybackAttempt)
    #expect(fallbackAttempt.candidate == proxy)
    #expect(fallbackAttempt.number == 2)
    #expect(facts.prefix(2) == [.streamFailed(initialAttempt), .proxyFallback(fallbackAttempt)])
    player.proxyProbe?.cancel()
    player.prepareCurrentCandidate()
    #expect(facts == [.streamFailed(initialAttempt), .proxyFallback(fallbackAttempt)])
    #expect(player.bufferingTask == nil)
    player.pause()
    #expect(player.proxyProbe == nil)
  }
}

extension RadioPlayerTests {
  @Test @MainActor func songChangesRestoreCachedStationArtwork() throws {
    let player = RadioPlayer()
    let streamURL = try #require(URL(string: "https://example.com/stream"))
    let artworkURL = URL(fileURLWithPath: "/station.jpg")
    player.station = RadioStation(id: UUID(), name: "Station", streamURL: streamURL, artworkURL: artworkURL)
    let stationArtwork = try #require(player.artwork)
    let first = try RadioSong(rawMetadata: "Artist - First")
    first.cancelMetadataTask()
    let songArtwork = RadioArtwork(url: URL(fileURLWithPath: "/song.jpg"))
    first.artwork = songArtwork
    player.song = first
    #expect(player.artwork === songArtwork)
    let second = try RadioSong(rawMetadata: "Artist - Second")
    second.cancelMetadataTask()
    player.song = second
    #expect(player.artwork === stationArtwork)
    player.song = nil
    #expect(player.artwork === stationArtwork)
    player.station = nil
    #expect(player.artwork == nil)
  }

  @Test @MainActor func firstProxyAttemptIsNotFallback() throws {
    let player = RadioPlayer()
    let url = try #require(URL(string: "https://example.com/proxy"))
    let proxy = RadioStreamCandidate(url: url, transport: .proxy)
    player.station = RadioStation(id: UUID(), name: "Station", streamURL: url, streams: [proxy])
    defer { player.station = nil }
    var facts = [RadioPlayer.PlaybackFact]()
    player.playbackFactHandler = { facts.append($0) }
    player.isPlaybackRequested = true
    player.prepareCurrentCandidate()
    #expect(facts.isEmpty)
    player.proxyProbe?.cancel()
    player.prepareCurrentCandidate()
    #expect(facts.isEmpty)
  }

  @Test @MainActor func restoringStationMetadataDoesNotPauseSystemPlayback() throws {
    let nowPlaying = NowPlaying()
    let station = RadioStation(id: UUID(), name: "FIP", streamURL: try #require(URL(string: "https://icecast.radiofrance.fr/fip-hifi.aac")))
    defer { nowPlaying.clear() }
    nowPlaying.setRadioStation(station)
    nowPlaying.setPlaybackState(isPlaying: true)
    nowPlaying.setSong(artist: "Artist", title: "Title")
    nowPlaying.setRadioStation(station)
    #expect(MPNowPlayingInfoCenter.default().playbackState == .playing)
  }

  @Test @MainActor func pauseAndResumeFactsFollowActualListening() throws {
    let player = RadioPlayer()
    let url = try #require(URL(string: "https://icecast.radiofrance.fr/fip-hifi.aac"))
    player.station = RadioStation(id: UUID(), name: "FIP", streamURL: url)
    defer { player.station = nil }
    let attempt = try #require(player.currentPlaybackAttempt)
    var facts = [RadioPlayer.PlaybackFact]()
    player.playbackFactHandler = { facts.append($0) }
    player.isPlaybackRequested = true
    player.beginListening()
    player.pause()
    #expect(facts == [.started(attempt), .paused(.user, attempt)])
    player.systemIntegrationIsActive = true
    #expect(player.startPlayback())
    #expect(facts == [.started(attempt), .paused(.user, attempt)])
    player.beginListening()
    #expect(facts == [.started(attempt), .paused(.user, attempt), .resumed(attempt)])
  }
}

#if os(iOS) && !compiler(>=6.4)
  extension RadioPlayerTests {
    @Test @MainActor func equalizerIsUnsupportedWhenTapCannotCompile() {
      let player = RadioPlayer()
      #expect(!player.isEqualizerOutputSupported)
      #expect(player.equalizerAvailability == .unsupportedSystem)
      player.updateEqualizer(.init())
      #expect(player.equalizerAvailability == .unsupportedSystem)
    }
  }
#endif

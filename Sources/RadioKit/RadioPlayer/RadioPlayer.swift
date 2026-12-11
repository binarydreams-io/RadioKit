//
//  RadioPlayer.swift
//  RadioKit
//
//  Created by Leonid Frolov on 08.05.2023.
//

import AVFoundation
import Network
import Observation

/// Plays internet radio stations through `AVPlayer`.
///
/// Setting ``station`` loads its stream candidates and leaves the player paused.
/// A failing stream advances to the next candidate. A lost network does not
/// advance the stream chain.
@MainActor
@Observable public final class RadioPlayer: NSObject {
  /// The shared player instance.
  public static let shared = RadioPlayer()

  /// The current high-level status of the player.
  public internal(set) var status: Status = .noStation

  /// The current playback state of the player.
  public internal(set) var playback: PlaybackState = .paused {
    didSet {
      guard playback != oldValue else { return }

      let isPlaying = playback == .playing
      nowPlaying?.setPlaybackState(isPlaying: isPlaying)
      groupSynchronizer?.setPlaying(isPlaying)
    }
  }

  /// The playback volume in the range `0...1`.
  ///
  /// The value controls `AVPlayer.volume` and persists in `UserDefaults`.
  public var volume: Float = RadioPlayer.loadPersistedVolume() {
    didSet {
      let normalized = Self.normalizedVolume(volume)
      if volume != normalized {
        volume = normalized
      }

      guard normalized != oldValue else { return }
      player.volume = normalized * transientOutputGain
      UserDefaults.standard.set(normalized, forKey: Self.volumeDefaultsKey)
    }
  }

  /// A multiplier in `0...1` applied to playback volume for this process.
  public var transientOutputGain: Float = 1 {
    didSet {
      let normalized = Self.normalizedVolume(transientOutputGain)
      if transientOutputGain != normalized {
        transientOutputGain = normalized
      }

      guard normalized != oldValue else { return }
      player.volume = volume * normalized
    }
  }

  /// The current network reachability state.
  public internal(set) var network: NetworkState = .satisfied

  /// The station selected for playback.
  public var station: RadioStation? {
    willSet {
      tearDownPlayer()
      resetObservers()
      shouldResumeAfterNetworkRecovery = false
      wasPlaybackActiveBeforeInterruption = false
    }

    didSet {
      playbackSelectionID = station.map { _ in UUID() }
      listening.resetSelection()
      resumeFactPending = false
      didReportProxyFallback = false
      guard let station else {
        stationArtwork = nil
        artwork = nil
        status = .noStation
        chain = nil
        deactivateSystemIntegration()
        return
      }

      stationArtwork = makeArtwork(for: station)
      artwork = stationArtwork
      status = .idle
      chain = StreamChain(station.streams)
      nowPlaying?.setRadioStation(station)
      nowPlaying?.setArtwork(artwork?.image?.mediaItemArtwork)
      groupSynchronizer?.setLastStation(station)
    }
  }

  /// Receives stream-failure events for optional host-app reporting.
  @ObservationIgnored
  public var eventHandler: ((_ event: PlaybackEvent) -> Void)?

  /// Receives playback facts with the current station and stream attempt.
  @ObservationIgnored
  public var playbackFactHandler: ((PlaybackFact) -> Void)?

  /// Identifies the current selection across retries and stream changes.
  public private(set) var playbackSelectionID: UUID?

  /// Whether the current stream is playing audio.
  public var isActuallyPlaying: Bool {
    listening.isActive
  }

  /// Active listening time since this player was created.
  public var totalListeningTime: Duration {
    listening.totalTime(at: .now)
  }

  /// Whether the player has an active playback request.
  public var hasPlaybackIntent: Bool {
    isPlaybackRequested
  }

  /// Return `false` before playback starts or continues to cancel that request.
  @ObservationIgnored
  public var playbackContinuationHandler: ((PlaybackContinuation) -> Bool)?

  #if os(iOS)
    /// Whether the current stream can apply equalization on this audio route.
    public internal(set) var equalizerAvailability: RadioEqualizerAvailability = {
      #if compiler(>=6.4)
        if #available(iOS 27, *) {
          return .noStream
        }
      #endif
      return .unsupportedSystem
    }()

    @ObservationIgnored var equalizerConfiguration: RadioEqualizerConfiguration?
    @ObservationIgnored var equalizerTap: RadioEqualizerTap?
    @ObservationIgnored var equalizerMonitor: Task<Void, Never>?
  #endif

  @ObservationIgnored
  var chain: StreamChain?

  /// The App Group synchronizer that receives station and playback changes.
  public var groupSynchronizer: RadioGroupSynchronizer? {
    didSet {
      if let station {
        groupSynchronizer?.setLastStation(station)
      }
      groupSynchronizer?.setPlaying(playback == .playing)
    }
  }

  /// The song that the current stream reports, if available.
  public internal(set) var song: RadioSong? {
    willSet {
      guard let newMetadata = newValue else { return }

      _ = withObservationTracking {
        newMetadata.artwork
      } onChange: { [weak self, weak newMetadata] in
        Task { @MainActor [weak self, weak newMetadata] in
          guard
            let self,
            let newMetadata,
            song === newMetadata,
            isPlaybackRequested
          else { return }

          artwork = newMetadata.artwork ?? stationArtwork
        }
      }
    }

    didSet {
      oldValue?.cancelMetadataTask()

      if let song {
        nowPlaying?.setSong(artist: song.artist, title: song.title)
      } else {
        nowPlaying?.setRadioStation(station)
      }
      artwork = song?.artwork ?? stationArtwork
    }
  }

  /// The current song artwork, or the station artwork when no song is known.
  public internal(set) var artwork: RadioArtwork? {
    didSet {
      nowPlaying?.setArtwork(artwork?.image?.mediaItemArtwork)
      guard let newArtwork = artwork, newArtwork !== oldValue else { return }

      _ = withObservationTracking {
        newArtwork.image
      } onChange: { [weak self, weak newArtwork] in
        Task { @MainActor [weak self, weak newArtwork] in
          guard let self, let newArtwork, artwork === newArtwork else { return }
          nowPlaying?.setArtwork(newArtwork.image?.mediaItemArtwork)
        }
      }
    }
  }

  /// The unparsed metadata string last delivered by the stream.
  public internal(set) var rawMetadata: String?

  /// The previous name of ``song``.
  @available(*, deprecated, renamed: "song")
  public var songMetadata: RadioSong? {
    song
  }

  private static let volumeDefaultsKey = "PlaybackVolume"

  static func normalizedVolume(_ value: Float) -> Float {
    guard value.isNaN == false else { return 0 }
    return min(max(value, 0), 1)
  }

  private static func loadPersistedVolume() -> Float {
    let defaults = UserDefaults.standard
    guard defaults.object(forKey: volumeDefaultsKey) != nil else { return 1 }
    return normalizedVolume(defaults.float(forKey: volumeDefaultsKey))
  }

  override init() {
    super.init()
    player.volume = volume
  }

  let player = AVPlayer()
  var playerItem: AVPlayerItem?
  var nowPlaying: NowPlaying?
  var commandCenter: CommandCenter?
  var metadataDelegate: MetadataOutputDelegate?
  var networkMonitor: NWPathMonitor?
  var itemGeneration: UInt64 = 0
  var isPlaybackRequested = false
  var shouldResumeAfterNetworkRecovery = false
  var systemIntegrationIsActive = false
  var listening = PlaybackListening()
  var resumeFactPending = false
  var didReportProxyFallback = false

  @ObservationIgnored var listeningTask: Task<Void, Never>?
  @ObservationIgnored private var stationArtwork: RadioArtwork?
  @ObservationIgnored var proxyProbe: Task<Void, Never>?
  @ObservationIgnored var bufferingTask: Task<Void, Never>?

  #if os(iOS) || os(tvOS)
    var interruptionObserver: NSObjectProtocol?
    var wasPlaybackActiveBeforeInterruption = false
  #else
    var wasPlaybackActiveBeforeInterruption = false
  #endif

  var timeControlStatusObserver: NSKeyValueObservation?
  var statusObserver: NSKeyValueObservation?

  private func makeArtwork(for station: RadioStation) -> RadioArtwork? {
    station.artworkURL.map { RadioArtwork(url: $0) }
  }
}

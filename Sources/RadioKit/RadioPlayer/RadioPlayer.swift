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

  /// The transport state, including buffering. Use ``isActuallyPlaying`` to track listening.
  public internal(set) var playback: PlaybackState = .paused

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

  private var selectedStation: RadioStation?

  /// The station selected for playback.
  public var station: RadioStation? {
    get { selectedStation }
    set {
      // The final listening fact can synchronously select and start another station.
      guard tearDownPlayer() else { return }
      shouldResumeAfterNetworkRecovery = false
      wasPlaybackActiveBeforeInterruption = false
      selectedStation = newValue
      playbackSelectionID = station.map { _ in UUID() }
      listening.resetSelection()
      resumeFactPending = false
      didReportProxyFallback = false
      guard let station else {
        stationArtwork = nil
        status = .noStation
        chain = nil
        deactivateSystemIntegration()
        return
      }

      stationArtwork = makeArtwork(for: station)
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

  var chain: StreamChain?

  /// The App Group synchronizer that receives station and playback changes.
  public var groupSynchronizer: RadioGroupSynchronizer? {
    didSet {
      if let station {
        groupSynchronizer?.setLastStation(station)
      }
      groupSynchronizer?.setPlaying(isActuallyPlaying)
    }
  }

  /// The song that the current stream reports, if available.
  public internal(set) var song: RadioSong? {
    didSet {
      oldValue?.cancelMetadataTask()
      if let song {
        nowPlaying?.setSong(artist: song.artist, title: song.title)
      } else {
        nowPlaying?.setRadioStation(station)
      }
      nowPlaying?.setArtwork(artwork?.image?.mediaItemArtwork)
    }
  }

  /// The song cover when ready, falling back to the station's loaded logo.
  /// If neither image is ready, the preferred source still exposes its URL.
  public var artwork: RadioArtwork? {
    // Equal URLs can belong to distinct loading tasks after a new selection.
    _ = playbackSelectionID
    let cover = song?.artwork
    if cover?.image != nil {
      return cover
    }
    if stationArtwork?.image != nil {
      return stationArtwork
    }
    return cover ?? stationArtwork
  }

  func observeNowPlayingArtwork() {
    guard let nowPlaying else { return }
    let image = withObservationTracking {
      artwork?.image
    } onChange: { [weak self, weak nowPlaying] in
      Task { @MainActor [weak self, weak nowPlaying] in
        guard let self, let nowPlaying, self.nowPlaying === nowPlaying else { return }
        observeNowPlayingArtwork()
      }
    }
    nowPlaying.setArtwork(image?.mediaItemArtwork)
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

  isolated deinit {
    listeningTask?.cancel()
    cancelItemWork()
    deactivateSystemIntegration()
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
  private var stationArtwork: RadioArtwork?
  @ObservationIgnored var proxyProbe: Task<Void, Never>?
  @ObservationIgnored var bufferingTask: Task<Void, Never>?
  @ObservationIgnored var itemEndObservers: [NSObjectProtocol] = []
  @ObservationIgnored var itemEndedDuringInterruption = false
  @ObservationIgnored var wasPlaybackActiveBeforeInterruption = false
  @ObservationIgnored var pendingApprovalGeneration: UInt64?

  #if os(iOS) || os(tvOS)
    var interruptionObserver: NSObjectProtocol?
  #endif

  var timeControlStatusObserver: NSKeyValueObservation?
  var statusObserver: NSKeyValueObservation?

  private func makeArtwork(for station: RadioStation) -> RadioArtwork? {
    station.artworkURL.map { RadioArtwork(url: $0) }
  }
}

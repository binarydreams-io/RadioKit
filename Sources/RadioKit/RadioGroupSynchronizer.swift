//
//  RadioGroupSynchronizer.swift
//  RadioKit
//
//  Created by Leonid Frolov on 08.11.2023.
//

import Foundation
#if canImport(WidgetKit)
  import WidgetKit
#endif

/// Stores playback state in an App Group for widgets and app extensions.
@MainActor
@Observable public final class RadioGroupSynchronizer {
  @ObservationIgnored private let defaults: UserDefaults?
  @ObservationIgnored private let reloadTimelines: @MainActor () -> Void
  @ObservationIgnored private var lastStationData: Data?

  /// The most recently played station in the shared suite.
  public internal(set) var lastStation: RadioStation?

  /// Whether the player is actually playing, excluding buffering and interruptions.
  public internal(set) var isPlaying: Bool

  /// Creates a synchronizer for an App Group suite.
  /// - Parameter suiteName: The suite name shared by the app and its extensions.
  public convenience init(suiteName: String) {
    self.init(defaults: UserDefaults(suiteName: suiteName)) {
      #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
      #endif
    }
  }

  init(
    defaults: UserDefaults?,
    reloadTimelines: @escaping @MainActor () -> Void
  ) {
    self.defaults = defaults
    self.reloadTimelines = reloadTimelines
    let data = defaults?.data(forKey: Keys.lastRadioStation)
    self.lastStationData = data
    self.lastStation = Self.decodeStation(data)
    self.isPlaying = defaults?.bool(forKey: Keys.isPlaying) ?? false
  }
}

// MARK: - Methods

extension RadioGroupSynchronizer {
  /// The previous name of ``lastStation``.
  @available(*, deprecated, renamed: "lastStation")
  public var lastRadioStation: RadioStation? {
    lastStation
  }

  /// Stores a station as the most recently played station.
  /// - Parameter station: The station to store.
  public func setLastStation(_ station: RadioStation) {
    guard let defaults else { return }
    // Another writer may have updated the suite since this instance last published.
    let stored = defaults.data(forKey: Keys.lastRadioStation)
    let current = stored == lastStationData ? lastStation : Self.decodeStation(stored)
    let changed = station != current
    if changed {
      do {
        let data = try JSONEncoder().encode(station)
        defaults.set(data, forKey: Keys.lastRadioStation)
        lastStationData = data
      } catch {
        Log.error("Last-station encoding failed: \(error.localizedDescription)")
        return
      }
    } else {
      lastStationData = stored
    }
    if lastStation != station {
      lastStation = station
    }
    if changed {
      reloadTimelines()
    }
  }

  /// Stores whether playback is currently active.
  /// - Parameter isPlaying: `true` if playback is active.
  public func setPlaying(_ isPlaying: Bool) {
    guard let defaults else { return }
    let changed = defaults.bool(forKey: Keys.isPlaying) != isPlaying
    if changed {
      defaults.set(isPlaying, forKey: Keys.isPlaying)
    }
    if self.isPlaying != isPlaying {
      self.isPlaying = isPlaying
    }
    if changed {
      reloadTimelines()
    }
  }
}

extension RadioGroupSynchronizer {
  fileprivate enum Keys {
    static let lastRadioStation = "lastRadioStation"
    static let isPlaying = "isPlayingNow"
  }

  fileprivate static func decodeStation(_ data: Data?) -> RadioStation? {
    guard let data else { return nil }

    do {
      return try JSONDecoder().decode(RadioStation.self, from: data)
    } catch {
      Log.error("Last-station decoding failed: \(error.localizedDescription)")
      return nil
    }
  }
}

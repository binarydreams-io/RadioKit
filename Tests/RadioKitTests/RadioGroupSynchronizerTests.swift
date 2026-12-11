import Foundation
import Observation
import Testing

@testable import RadioKit

struct RadioGroupSynchronizerTests {
  @MainActor
  @Test func playbackStateIsObservableAndWritesAreIdempotent() async throws {
    let suiteName = "RadioGroupSynchronizerTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var reloadCount = 0
    let synchronizer = RadioGroupSynchronizer(defaults: defaults) {
      reloadCount += 1
    }

    await confirmation("Playback observation fires once") { observed in
      withObservationTracking {
        _ = synchronizer.isPlaying
      } onChange: {
        observed()
      }

      synchronizer.setPlaying(true)
    }

    #expect(synchronizer.isPlaying)
    #expect(defaults.bool(forKey: "isPlayingNow"))
    #expect(reloadCount == 1)

    synchronizer.setPlaying(true)
    #expect(reloadCount == 1)
  }

  @MainActor
  @Test func stationWritesAreCachedAndIdempotent() throws {
    let suiteName = "RadioGroupSynchronizerTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var reloadCount = 0
    let synchronizer = RadioGroupSynchronizer(defaults: defaults) {
      reloadCount += 1
    }
    let station = RadioStation(
      id: UUID(),
      name: "Example Radio",
      streamURL: try #require(URL(string: "https://example.com/radio"))
    )

    synchronizer.setLastStation(station)
    #expect(synchronizer.lastStation == station)
    #expect(reloadCount == 1)

    synchronizer.setLastStation(station)
    #expect(reloadCount == 1)

    let restored = RadioGroupSynchronizer(defaults: defaults) {}
    #expect(restored.lastStation == station)
  }

  @MainActor
  @Test func attachingPlayerSavesSelectedStation() throws {
    let suiteName = "RadioGroupSynchronizerTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let synchronizer = RadioGroupSynchronizer(defaults: defaults) {}
    let player = RadioPlayer()
    let station = RadioStation(id: UUID(), name: "Station", streamURL: try #require(URL(string: "https://example.com/stream")))
    player.station = station
    player.groupSynchronizer = synchronizer
    #expect(synchronizer.lastStation == station)
    #expect(RadioGroupSynchronizer(defaults: defaults) {}.lastStation == station)
  }

  @MainActor
  @Test func attachingPausedPlayerClearsStalePlayingFlagAndPreservesStation() throws {
    let suiteName = "RadioGroupSynchronizerTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let station = RadioStation(
      id: try #require(UUID(uuidString: "562DF7BE-E482-4139-929A-A3104807F05F")),
      name: "FIP",
      streamURL: try #require(URL(string: "https://icecast.radiofrance.fr/fip-hifi.aac"))
    )
    let seededSynchronizer = RadioGroupSynchronizer(defaults: defaults) {}
    seededSynchronizer.setLastStation(station)
    seededSynchronizer.setPlaying(true)

    let synchronizer = RadioGroupSynchronizer(defaults: defaults) {}
    let player = RadioPlayer()
    player.groupSynchronizer = synchronizer
    let restored = RadioGroupSynchronizer(defaults: defaults) {}

    #expect(restored.isPlaying == false)
    #expect(restored.lastStation == station)
  }
}

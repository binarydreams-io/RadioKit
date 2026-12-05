import Foundation
import RadioKit

guard let streamURL = URL(string: "https://radio.example/live") else {
  fatalError("The fixture stream URL is invalid")
}

let stream = RadioStreamCandidate(url: streamURL, codec: "AAC", rank: 0)
let station = RadioStation(
  id: UUID(),
  name: "Fixture Radio",
  subtitle: "Compile fixture",
  streamURL: streamURL,
  streams: [stream]
)

_ = RadioStation(id: UUID(), name: "Fixture Radio", streams: [stream])

print("RadioKit consumer: \(station.name) uses \(station.streams.count) stream")
print(RadioKitRelease.version)

@MainActor func consumePlayerAPI(_ player: RadioPlayer) {
  let _: RadioArtworkImage? = player.artwork?.image
  #if os(iOS)
    let _: Bool = player.isEqualizerOutputSupported
  #endif
  player.playbackFactHandler = { fact in
    switch fact {
    case .paused(.user, _), .resumed: break
    default: break
    }
  }
}

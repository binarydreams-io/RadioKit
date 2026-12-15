import Foundation
import Testing

@testable import RadioKit

struct RadioStationTests {
  @Test func initializerCreatesDefaultStreamCandidate() throws {
    let streamURL = try #require(URL(string: "https://example.com/radio"))
    let station = RadioStation(
      id: UUID(),
      name: "Example Radio",
      streamURL: streamURL
    )

    #expect(station.streams == [RadioStreamCandidate(url: streamURL)])
  }

  @Test(arguments: ["", #","streams":null"#, #","streams":[]"#])
  func decodingAllowsMissingOptionalFieldsAndStreams(streams: String) throws {
    let data = Data(
      #"{"id":"9B49455B-EF2B-4D3C-86B2-52D211A06E5F","name":"Example Radio","streamURL":"https://radio.invalid/live"\#(streams)}"#
        .utf8
    )

    let station = try JSONDecoder().decode(RadioStation.self, from: data)

    #expect(station.subtitle == nil)
    #expect(station.artworkURL == nil)
    #expect(station.streams == [RadioStreamCandidate(url: station.streamURL)])
    #expect(station.streams.first?.transport == .direct)
  }

  @Test func decodesExistingStreamCandidatesWithoutTransport() throws {
    let data = Data(
      #"{"url":"https://radio.invalid/fip-hifi.aac","rank":0,"isOffline":false}"#.utf8
    )

    let candidate = try JSONDecoder().decode(RadioStreamCandidate.self, from: data)

    #expect(candidate.transport == .direct)
  }

  @Test func decodingRejectsMalformedOptionalField() {
    let data = Data(
      #"{"id":"9B49455B-EF2B-4D3C-86B2-52D211A06E5F","name":"Example Radio","info":42,"streamURL":"https:\/\/example.com\/radio"}"#
        .utf8
    )

    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(RadioStation.self, from: data)
    }
  }

  @Test func decodingRejectsMalformedStreamsField() {
    let data = Data(
      #"{"id":"9B49455B-EF2B-4D3C-86B2-52D211A06E5F","name":"Example Radio","streamURL":"https:\/\/example.com\/radio","streams":"invalid"}"#
        .utf8
    )

    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(RadioStation.self, from: data)
    }
  }
}

extension RadioStationTests {
  @Test @MainActor func candidatesInitializerUsesFirstPlaybackAttempt() throws {
    let offline = RadioStreamCandidate(url: try #require(URL(string: "https://radio.invalid/offline")), rank: 0, isOffline: true)
    let lowerPriority = RadioStreamCandidate(url: try #require(URL(string: "https://radio.invalid/lower")), rank: 3)
    let best = RadioStreamCandidate(url: try #require(URL(string: "https://radio.invalid/fip-hifi.aac")), rank: 1)
    let proxy = RadioStreamCandidate(url: try #require(URL(string: "https://proxy.invalid/stream?slug=fip")), transport: .proxy)
    #expect(RadioStation(id: UUID(), name: "FIP", streams: []) == nil)

    for (streams, expected) in [([proxy, offline, lowerPriority, best], best), ([proxy], proxy)] {
      let station = try #require(RadioStation(id: UUID(), name: "FIP", streams: streams))
      let player = RadioPlayer()
      player.station = station
      #expect(station.streamURL == expected.url)
      #expect(player.currentPlaybackAttempt?.candidate == expected)
      let decoded = try JSONDecoder().decode(RadioStation.self, from: JSONEncoder().encode(station))
      #expect(decoded == station)
      player.station = nil
    }
  }
}

import Foundation
import Observation
import Testing
import os

@testable import RadioKit

@MainActor
struct RadioArtworkTests {
  /// A 1 x 1 PNG filled with RGB (17, 85, 119).
  nonisolated static let png = Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAD0lEQVR4AQEEAPv/ABFVdwFYAN54J451AAAAAElFTkSuQmCC"
  )!

  @Test func stationImageRemainsVisibleUntilTheSongImageArrives() async throws {
    let player = RadioPlayer()
    defer { player.station = nil }
    player.station = RadioStation(
      id: UUID(), name: "Local", streamURL: URL(fileURLWithPath: "/dev/null"), artworkURL: URL(fileURLWithPath: "/logo")
    )
    let logo = try #require(player.artwork)
    logo.image = RadioArtworkImage(data: Self.png)
    try #require(logo.image != nil)
    let song = try RadioSong(rawMetadata: "Artist - Song")
    song.cancelMetadataTask()
    let cover = RadioArtwork(url: URL(fileURLWithPath: "/cover"))
    song.artwork = cover
    player.song = song
    #expect(player.artwork === logo)

    await confirmation("Ready artwork replaces the logo") { changed in
      withObservationTracking {
        _ = player.artwork
      } onChange: {
        changed()
      }
      cover.image = RadioArtworkImage(data: Self.png)
    }
    #expect(player.artwork === cover)
    player.song = nil
    #expect(player.artwork === logo)
  }

  @Test func lateLogoAndDiscardedCoverCannotHideCurrentArtwork() throws {
    let player = RadioPlayer()
    defer { player.station = nil }
    player.station = RadioStation(
      id: UUID(), name: "Local", streamURL: URL(fileURLWithPath: "/dev/null"), artworkURL: URL(fileURLWithPath: "/logo")
    )
    let logo = try #require(player.artwork)
    let song = try RadioSong(rawMetadata: "Artist - Old")
    song.cancelMetadataTask()
    let cover = RadioArtwork(url: URL(fileURLWithPath: "/old-cover"))
    song.artwork = cover
    player.song = song
    logo.image = RadioArtworkImage(data: Self.png)
    try #require(logo.image != nil)
    #expect(player.artwork === logo)
    player.song = nil
    cover.image = logo.image
    #expect(player.artwork === logo)
  }

  @Test func averageColorPreservesTheOriginalWorkingSpace() async throws {
    let image = try #require(RadioArtworkImage(data: Self.png))
    let color = await RadioArtwork.averageColor(of: image)
    let components = try #require(color?.components)
    #expect(components.map { Int(($0 * 255).rounded()) } == [17, 85, 119, 255])
  }

  @Test func observingArtworkFollowsAReselectionWithTheSameLogoURL() async throws {
    let player = RadioPlayer()
    defer { player.station = nil }
    let local = URL(fileURLWithPath: "/dev/null")
    let station = RadioStation(id: UUID(), name: "Local", streamURL: local, artworkURL: local)
    player.station = station
    let previous = try #require(player.artwork)
    await confirmation("Artwork observers follow the new image source") { changed in
      withObservationTracking {
        _ = player.artwork?.image
      } onChange: {
        changed()
      }
      player.station = station
      player.artwork?.image = RadioArtworkImage(data: Self.png)
    }
    #expect(player.artwork?.image != nil)
    #expect(previous.image == nil)
  }
}

extension RadioArtworkTests {
  @Test(arguments: [
    ("declared", RadioArtwork.Error.responseTooLarge),
    ("streamed", RadioArtwork.Error.responseTooLarge),
    ("wide", RadioArtwork.Error.imageDimensionsTooLarge),
    ("missing", RadioArtwork.Error.invalidServerResponse),
    ("unsolicited", RadioArtwork.Error.invalidServerResponse),
    ("corrupt", RadioArtwork.Error.unsupportedImageType),
  ])
  func rejectsInvalidResponses(path: String, expected: RadioArtwork.Error) async throws {
    let url = try #require(URL(string: "https://artwork.invalid/\(path)"))
    let loader = makeLoader()
    await #expect(throws: expected) {
      _ = try await loader.revalidatedImage(for: url, against: nil)
    }
  }

  @Test func validatedArtworkSupportsConditionalRequests() async throws {
    let url = try #require(URL(string: "https://artwork.invalid/conditional"))
    let loader = makeLoader()
    let fresh = try await loader.revalidatedImage(for: url.appendingPathComponent("initial"), against: nil)
    let image = try #require(fresh)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "art-1"]))
    let cached = ArtworkLoader.CachedArtwork(image: image, data: Self.png, response: response)
    let updated = try await loader.revalidatedImage(for: url, against: cached)
    #expect(updated == nil)
  }

  @Test func loadedArtworkPublishesColorAndSystemImage() async throws {
    let url = try #require(URL(string: "https://artwork.invalid/conditional/initial"))
    let logo = RadioArtwork(url: url, loader: makeLoader())
    let request = try #require(logo.fetchTask)
    await request.value
    let image = try #require(logo.image)
    #expect(logo.backgroundColor != nil)
    #expect(logo.isBackgroundDark == true)
    #expect(image.mediaItemArtwork.bounds.size == image.size)
  }

  @Test func missingSongCoverKeepsDecodedStationLogo() async throws {
    let player = RadioPlayer()
    defer { player.station = nil }
    let local = URL(fileURLWithPath: "/dev/null")
    player.station = RadioStation(id: UUID(), name: "Local", streamURL: local, artworkURL: local)
    let logo = try #require(player.artwork)
    let loader = makeLoader()
    let imageURL = try #require(URL(string: "https://artwork.invalid/conditional/initial"))
    logo.image = try await loader.revalidatedImage(for: imageURL, against: nil)
    try #require(logo.image != nil)
    let song = try RadioSong(rawMetadata: "Artist - Song")
    song.cancelMetadataTask()
    let missing = try #require(URL(string: "https://artwork.invalid/missing"))
    let cover = RadioArtwork(url: missing, loader: loader)
    song.artwork = cover
    player.song = song
    let request = try #require(cover.fetchTask)
    await request.value
    #expect(cover.image == nil)
    #expect(player.artwork === logo)
    #expect(player.artwork?.image != nil)
  }

  @Test func rejectsOversizedResponseBeforeTransferFinishes() async throws {
    let url = try #require(URL(string: "https://artwork.invalid/oversized/\(UUID().uuidString)"))
    let loader = makeLoader()
    await #expect(throws: RadioArtwork.Error.responseTooLarge) {
      _ = try await loader.revalidatedImage(for: url, against: nil)
    }
    try await waitForChange { !ArtworkResponse.pending.withLock { $0.contains(url) } }
    withExtendedLifetime(loader) {}
  }

  @Test func discardingArtworkCancelsOutstandingRequest() async throws {
    let url = try #require(URL(string: "https://artwork.invalid/pending/\(UUID().uuidString)"))
    let loader = makeLoader()
    var artwork: RadioArtwork? = RadioArtwork(url: url, loader: loader)
    weak let weakArtwork = artwork
    try await waitForChange { ArtworkResponse.pending.withLock { $0.contains(url) } }
    artwork = nil
    try await waitForChange { weakArtwork == nil && !ArtworkResponse.pending.withLock { $0.contains(url) } }
  }

  private func makeLoader() -> ArtworkLoader {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ArtworkResponse.self]
    return ArtworkLoader(configuration: configuration)
  }
}

private final class ArtworkResponse: URLProtocol {
  static let pending = OSAllocatedUnfairLock(initialState: Set<URL>())

  override static func canInit(with request: URLRequest) -> Bool {
    request.url?.host == "artwork.invalid"
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else { return }
    var body = RadioArtworkTests.png
    var headers = ["Content-Type": "image/png"]
    var status = 200
    switch url.pathComponents.dropFirst().first {
    case "pending":
      _ = Self.pending.withLock { $0.insert(url) }
      return
    case "missing":
      status = 404
    case "unsolicited":
      status = 304
      body = Data()
    case "corrupt":
      body = Data("invalid".utf8)
    case "declared", "oversized":
      headers["Content-Length"] = "8388609"
    case "streamed":
      body.append(Data(count: 8 * 1024 * 1024))
    case "wide":
      // A 4097 x 1 PNG, below the byte cap but outside the dimension limit.
      body = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAEAEAAAABCAIAAAA+gZcVAAAAI0lEQVR42u3BAQ0AAADCoPdPbQ43o" +
          "AAAAAAAAAAAAAAAgAcDMAQAAbjircYAAAAASUVORK5CYII="
      )!
    case "conditional":
      if request.value(forHTTPHeaderField: "If-None-Match") == "art-1" {
        status = 304
        body = Data()
      } else if url.lastPathComponent != "initial" {
        status = 412
      }
    default:
      status = 400
    }
    guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
    let waitForCancellation = url.pathComponents.contains("oversized")
    if waitForCancellation {
      _ = Self.pending.withLock { $0.insert(url) }
      body = Data(count: 64 * 1024)
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    if waitForCancellation {
      return
    }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {
    if let url = request.url {
      _ = Self.pending.withLock { $0.remove(url) }
    }
  }
}

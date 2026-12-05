import Foundation

enum ProxyContentType {
  static func resolve(at url: URL) async throws -> String? {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 15
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }

    let (_, response) = try await session.bytes(from: url)
    guard let response = response as? HTTPURLResponse,
          (200 ... 299).contains(response.statusCode)
    else {
      throw URLError(.badServerResponse)
    }
    switch response.mimeType?.lowercased() {
    case "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl":
      return "application/vnd.apple.mpegurl"
    default:
      return nil
    }
  }
}

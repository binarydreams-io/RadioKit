import Foundation
import ImageIO

/// Owns the restricted HTTP session, cached bytes and image validation.
final class ArtworkLoader: Sendable {
  typealias Error = RadioArtwork.Error

  static let shared = ArtworkLoader()
  private static let maximumResponseSize = 8 * 1_024 * 1_024
  private static let maximumDimension = 4_096
  private static let maximumPixelCount = 16_777_216

  private let cache = URLCache(
    memoryCapacity: 16 * 1_024 * 1_024,
    diskCapacity: 64 * 1_024 * 1_024
  )
  private let session: URLSession

  init(configuration: URLSessionConfiguration = .default) {
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.urlCache = cache
    configuration.requestCachePolicy = .useProtocolCachePolicy
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 60
    self.session = URLSession(configuration: configuration, delegate: ArtworkSessionDelegate(), delegateQueue: nil)
  }

  deinit {
    session.invalidateAndCancel()
  }

  static func allows(_ url: URL?) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
    return url.user == nil && url.password == nil
  }

  struct CachedArtwork: Sendable {
    let image: PlatformImage
    let data: Data
    let response: HTTPURLResponse

    var revalidationHeader: (field: String, value: String)? {
      guard
        response.value(forHTTPHeaderField: "Cache-Control") == nil,
        response.value(forHTTPHeaderField: "Expires") == nil
      else { return nil }

      if let tag = response.value(forHTTPHeaderField: "ETag") {
        return ("If-None-Match", tag)
      }

      if let modified = response.value(forHTTPHeaderField: "Last-Modified") {
        return ("If-Modified-Since", modified)
      }

      return nil
    }
  }

  @concurrent
  func cachedArtwork(for url: URL) async -> CachedArtwork? {
    guard !Task.isCancelled, Self.allows(url) else { return nil }
    let request = URLRequest(url: url)
    guard let cached = cache.cachedResponse(for: request) else { return nil }
    guard let response = cached.response as? HTTPURLResponse,
      response.statusCode == 200, Self.allows(response.url),
      let image = try? Self.decodeImage(from: cached.data)
    else {
      cache.removeCachedResponse(for: request)
      return nil
    }
    return CachedArtwork(image: image, data: cached.data, response: response)
  }

  @concurrent
  func revalidatedImage(for url: URL, against cached: CachedArtwork?) async throws -> RadioArtworkImage? {
    guard Self.allows(url) else { throw Error.invalidURL }
    var request = URLRequest(url: url)
    if let header = cached?.revalidationHeader {
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.setValue(header.value, forHTTPHeaderField: header.field)
    }

    guard let data = try await readResponse(for: request, revalidating: cached != nil), data != cached?.data else { return nil }
    try Task.checkCancellation()
    return try Self.decodeImage(from: data)
  }

  private func readResponse(for request: URLRequest, revalidating: Bool) async throws -> Data? {
    let (bytes, response) = try await session.bytes(for: request)
    guard let response = response as? HTTPURLResponse, Self.allows(response.url) else {
      throw Error.invalidServerResponse
    }
    if revalidating, response.statusCode == 304 {
      return nil
    }
    guard response.statusCode == 200 else { throw Error.invalidServerResponse }
    return try await Self.collect(bytes, expectedLength: response.expectedContentLength)
  }

  private static func collect(_ bytes: URLSession.AsyncBytes, expectedLength: Int64) async throws -> Data {
    guard expectedLength <= maximumResponseSize else { throw Error.responseTooLarge }
    var data = Data()
    if expectedLength > 0 {
      data.reserveCapacity(Int(expectedLength))
    }
    for try await byte in bytes {
      guard data.count < Self.maximumResponseSize else { throw Error.responseTooLarge }
      if data.count.isMultiple(of: 4096) {
        try Task.checkCancellation()
      }
      data.append(byte)
    }
    return data
  }

  private static func decodeImage(from data: Data) throws -> PlatformImage {
    guard data.count <= maximumResponseSize else {
      throw Error.responseTooLarge
    }

    guard
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
        as? [CFString: Any],
      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
    else {
      throw Error.unsupportedImageType
    }

    guard
      width > 0,
      height > 0,
      width <= maximumDimension,
      height <= maximumDimension,
      width <= maximumPixelCount / height
    else {
      throw Error.imageDimensionsTooLarge
    }

    guard let image = PlatformImage(data: data) else {
      throw Error.unsupportedImageType
    }

    return image
  }
}

private final class ArtworkSessionDelegate: NSObject, URLSessionTaskDelegate {
  nonisolated func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(ArtworkLoader.allows(request.url) ? request : nil)
  }
}

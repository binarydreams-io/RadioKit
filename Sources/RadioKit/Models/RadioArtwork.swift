//
//  RadioArtwork.swift
//  RadioKit
//
//  Created by Leonid Frolov on 18.05.2023.
//

import Foundation

#if canImport(UIKit)
  import UIKit
#elseif os(macOS)
  import Cocoa
#endif

/// Artwork loaded for a radio station or song.
@MainActor
@Observable public final class RadioArtwork: Equatable {
  /// The source URL of the artwork image.
  public let url: URL
  /// The dominant background color derived from the artwork image.
  public internal(set) var backgroundColor: CGColor?
  /// The color for primary text drawn over the artwork.
  public internal(set) var primaryTextColor: CGColor?
  /// The color for secondary text drawn over the artwork.
  public internal(set) var secondaryTextColor: CGColor?
  /// Whether the derived background color is dark.
  public internal(set) var isBackgroundDark: Bool?

  /// The decoded image, or nil until artwork is available.
  public internal(set) var image: RadioArtworkImage?

  @ObservationIgnored private(set) var fetchTask: Task<Void, Never>?

  init(
    url: URL,
    backgroundColor: CGColor? = nil,
    primaryTextColor: CGColor? = nil,
    secondaryTextColor: CGColor? = nil,
    loader: ArtworkLoader = .shared
  ) {
    self.url = url
    self.primaryTextColor = primaryTextColor
    self.secondaryTextColor = secondaryTextColor
    self.backgroundColor = backgroundColor
    self.isBackgroundDark = backgroundColor?.isDark

    guard ArtworkLoader.allows(url) else {
      Log.error(Error.invalidURL.localizedDescription)
      return
    }

    // Keep the request independent of the model so deinit can cancel it in flight.
    let deriveColor = backgroundColor == nil
    self.fetchTask = Task { [weak self] in
      let cached = await loader.cachedArtwork(for: url)
      if let cached {
        await self?.publish(cached.image, deriveColor: deriveColor)
      }
      do {
        try Task.checkCancellation()
        if let image = try await loader.revalidatedImage(for: url, against: cached) {
          await self?.publish(image, deriveColor: deriveColor)
        }
      } catch {
        guard !Task.isCancelled else { return }
        Log.error("Artwork loading failed: \(error.localizedDescription)")
      }
    }
  }

  private func publish(_ image: RadioArtworkImage, deriveColor: Bool) async {
    guard !Task.isCancelled else { return }
    self.image = image
    guard deriveColor, let color = await Self.averageColor(of: image), !Task.isCancelled else { return }
    backgroundColor = color
    isBackgroundDark = color.isDark
  }

  isolated deinit {
    fetchTask?.cancel()
  }

  /// Returns whether two artwork values use the same source URL.
  /// - Parameters:
  ///   - lhs: The first artwork value to compare.
  ///   - rhs: The second artwork value to compare.
  /// - Returns: `true` if both values use the same source URL.
  public nonisolated static func == (lhs: RadioArtwork, rhs: RadioArtwork) -> Bool {
    lhs.url == rhs.url
  }

  @concurrent nonisolated static func averageColor(
    of image: PlatformImage
  ) async -> CGColor? {
    image.averageColor
  }
}

// MARK: - Errors

extension RadioArtwork {
  enum Error: LocalizedError {
    case invalidURL
    case invalidServerResponse
    case responseTooLarge
    case imageDimensionsTooLarge
    case unsupportedImageType

    var errorDescription: String? {
      switch self {
      case .invalidURL: "The artwork URL is not allowed"
      case .invalidServerResponse: "The artwork server response is invalid"
      case .responseTooLarge: "The artwork response exceeds the size limit"
      case .imageDimensionsTooLarge: "The artwork dimensions exceed the pixel limit"
      case .unsupportedImageType: "The artwork image type is not supported"
      }
    }
  }
}

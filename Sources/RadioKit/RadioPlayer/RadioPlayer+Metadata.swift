//
//  RadioPlayer+Metadata.swift
//  RadioKit
//
//  Created by Leonid Frolov on 11.09.2024.
//

@preconcurrency import AVFoundation

/// The metadata output delivers all callbacks on the main queue.
@MainActor
final class MetadataOutputDelegate: NSObject, @preconcurrency AVPlayerItemMetadataOutputPushDelegate {
  private var metadataTask: Task<Void, Never>?
  private let handler: @MainActor @Sendable (String?) -> Void

  init(handler: @escaping @MainActor @Sendable (String?) -> Void) {
    self.handler = handler
  }

  func metadataOutput(
    _ output: AVPlayerItemMetadataOutput,
    didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
    from track: AVPlayerItemTrack?
  ) {
    let items = groups.sorted { $0.timeRange.start > $1.timeRange.start }.map { group in
      group.items.compactMap { $0.copy() as? AVMetadataItem }
    }
    metadataTask?.cancel()
    metadataTask = Task { [handler] in
      let value = await Self.title(in: items)
      guard !Task.isCancelled else { return }
      handler(value)
    }
  }

  private static func title(in groups: [[AVMetadataItem]]) async -> String? {
    var rawValue: String?
    for items in groups {
      var formatted: String?
      for item in items {
        guard !Task.isCancelled else { return nil }
        guard let value = try? await item.load(.stringValue) else { continue }
        if item.identifier == .icyMetadataStreamTitle || item.commonKey == .commonKeyTitle {
          return value
        }
        if rawValue == nil {
          rawValue = value
        }
        if formatted == nil, (try? RadioSong.parse(rawMetadata: value)) != nil {
          formatted = value
        }
      }
      if let formatted {
        return formatted
      }
    }
    return rawValue
  }

  func cancel() {
    metadataTask?.cancel()
    metadataTask = nil
  }
}

extension RadioPlayer {
  func receiveMetadata(_ rawMetadata: String?, generation: UInt64) {
    guard generation == itemGeneration else { return }
    updateMetadata(rawMetadata: rawMetadata)
  }

  private func updateMetadata(rawMetadata: String?) {
    self.rawMetadata = rawMetadata

    guard let rawMetadata else {
      song = nil
      return
    }

    guard song?.rawMetadata != rawMetadata else { return }

    do {
      song = try RadioSong(rawMetadata: rawMetadata)
    } catch {
      song = nil
      Log.error(error.localizedDescription)
    }
  }
}

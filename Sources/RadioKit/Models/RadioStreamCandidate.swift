//
//  RadioStreamCandidate.swift
//  RadioKit
//
//  Created by Leonid Frolov on 01.08.2026.
//

import Foundation

/// One playable stream of a station, with the catalog metadata the player and
/// the host app need.
public struct RadioStreamCandidate: Codable, Equatable, Sendable {
  public enum Transport: String, Codable, Sendable {
    case direct
    case proxy
  }

  /// The stream address.
  public let url: URL
  /// The codec the catalog reports, or `nil` when it is unknown.
  public let codec: String?
  /// The preference order of the stream. A lower value plays first.
  public let rank: Int
  /// Whether the catalog last saw this stream as offline.
  public let isOffline: Bool
  /// Whether the endpoint belongs to the station or a fallback proxy.
  public let transport: Transport

  /// Creates a stream candidate.
  /// - Parameters:
  ///   - url: The stream address.
  ///   - codec: The codec the catalog reports.
  ///   - rank: The preference order. A lower value plays first.
  ///   - isOffline: Whether the catalog last saw the stream as offline.
  public init(url: URL, codec: String? = nil, rank: Int = 0, isOffline: Bool = false) {
    self.init(url: url, codec: codec, rank: rank, isOffline: isOffline, transport: .direct)
  }

  /// Creates a candidate with an explicit transport.
  public init(url: URL, codec: String? = nil, rank: Int = 0, isOffline: Bool = false, transport: Transport) {
    self.url = url
    self.codec = codec
    self.rank = rank
    self.isOffline = isOffline
    self.transport = transport
  }

  private enum CodingKeys: CodingKey {
    case url, codec, rank, isOffline, transport
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      url: try values.decode(URL.self, forKey: .url),
      codec: try values.decodeIfPresent(String.self, forKey: .codec),
      rank: try values.decode(Int.self, forKey: .rank),
      isOffline: try values.decode(Bool.self, forKey: .isOffline),
      transport: try values.decodeIfPresent(Transport.self, forKey: .transport) ?? .direct
    )
  }
}

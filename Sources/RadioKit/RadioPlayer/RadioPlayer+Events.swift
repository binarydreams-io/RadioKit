//
//  RadioPlayer+Events.swift
//  RadioKit
//
//  Created by Leonid Frolov on 01.08.2026.
//

import Foundation

extension RadioPlayer {
  /// A playback fact the host app may want to record.
  ///
  /// RadioKit must not depend on the analytics layer, so it reports these
  /// through ``RadioPlayer/eventHandler`` and lets the app decide what to do
  /// with them.
  public enum PlaybackEvent: Equatable, Sendable {
    /// One stream failed to play. The chain advances to the next candidate.
    case streamFailed(RadioStreamCandidate)
    /// Every stream of the current station failed.
    case stationExhausted(streamsTried: Int)
  }

  /// Identifies the stream in use when the player reports a playback fact.
  public struct PlaybackAttempt: Equatable, Sendable {
    public let selectionID: UUID
    public let stationID: UUID
    public let candidate: RadioStreamCandidate
    /// The one-based position of the candidate in the stream chain.
    public let number: Int
  }

  public enum PlaybackPauseReason: Equatable, Sendable {
    case user
    case application
  }

  public enum PlaybackContinuation: Equatable, Sendable {
    case userRequest
    case automatic
  }

  /// Playback events with the corresponding stream and selection context.
  public enum PlaybackFact: Equatable, Sendable {
    case started(PlaybackAttempt)
    case listened30Seconds(PlaybackAttempt)
    case resumed(PlaybackAttempt)
    case paused(PlaybackPauseReason, PlaybackAttempt?)
    case streamFailed(PlaybackAttempt)
    case proxyFallback(PlaybackAttempt)
    case stationExhausted(PlaybackAttempt, streamsTried: Int)
  }
}

extension RadioPlayer {
  /// The candidate at the current position in the stream chain.
  public var currentPlaybackAttempt: PlaybackAttempt? {
    guard let station, let playbackSelectionID, let chain, let candidate = chain.current else { return nil }
    return PlaybackAttempt(
      selectionID: playbackSelectionID,
      stationID: station.id,
      candidate: candidate,
      number: chain.triedCount
    )
  }
}

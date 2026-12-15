# Architecture

RadioKit publishes one Swift module for iOS, macOS, and tvOS.
Subsystem directories define implementation boundaries without creating more package products.

## Playback Pipeline

1. The host app assigns a `RadioStation` to `RadioPlayer.shared`.
2. The player sorts direct streams by availability, rank, and original order, then appends the first proxy candidate.
3. A playback request creates an `AVPlayerItem` for the current candidate after any proxy content-type check.
4. `AVPlayer` status observations update the public player state.
5. An ended stream, a failed item, or a 15-second buffering timeout produces a `PlaybackEvent` and advances the stream chain.
6. Exhausting the chain changes the player status to `streamFailed`.

A network loss pauses the current attempt without advancing the chain.
The player restarts the same candidate when the path recovers and the host permits playback.
An item generation check prevents earlier callbacks, timeouts, and host decisions from changing the current request.

## Metadata And Artwork

An `AVPlayerItemMetadataOutput` receives timed metadata.
RadioKit prioritizes title fields and splits at the first `Artist - Title` separator.
When the candidate changes, the player discards the old metadata and cancels outstanding catalog lookups.

When MusicKit access is authorized, the player requests the first matching Apple Music song.
The match can supply structured song data and artwork.
Without authorization or a result, parsed stream metadata remains available.

Artwork loading uses a dedicated `URLSession` without cookies or credential storage.
Cache validation, bounded response reads, image creation, and average-color calculation run off the main actor.
The player keeps a loaded station logo visible until a song cover becomes available.

## System Integration

The first valid playback request activates Now Playing information, remote commands, and network monitoring.
On iOS and tvOS, the same request activates the shared audio session for long-form playback.

Setting the station to `nil` removes RadioKit's remote-command targets, stops network monitoring, clears Now Playing information, and deactivates the audio session on iOS and tvOS.

## State And Concurrency

`RadioPlayer`, `RadioSong`, `RadioArtwork`, and `RadioGroupSynchronizer` use Observation on the main actor.
`RadioStation` and `RadioStreamCandidate` are value types that conform to `Sendable`.

The player stores volume in standard `UserDefaults`.
An optional `RadioGroupSynchronizer` stores the last station and actual listening state in an App Group suite.
Now Playing and widgets both follow `isActuallyPlaying` while the transport can also report `.playing` during buffering.

## Application Boundary

RadioKit owns playback coordination, failover, timed metadata, artwork loading, and system media integration.
The host app owns station catalogs, user interface, entitlements, permissions, analytics, privacy disclosures, and endpoint rights.

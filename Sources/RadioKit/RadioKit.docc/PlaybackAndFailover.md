# Playback And Failover

Understand candidate order, failures, and network recovery.

## Candidate Order

Each ``RadioStreamCandidate`` has a URL, a transport, an optional codec label, a rank, and an offline hint.
The codec label does not configure `AVPlayer`.

RadioKit applies this order:

1. Direct candidates with `isOffline == false` come first.
2. Candidates with lower `rank` values come first within each availability group.
3. Candidates with equal values keep their original array order.
4. The player appends the first proxy candidate. If the station has no direct streams, the proxy becomes its first attempt.

Offline candidates remain in the chain.
This behavior lets playback try them when every catalog hint is stale.

## Failure Behavior

RadioKit advances when the current live stream ends, the item fails, or buffering lasts 15 seconds without playback.
Both normal and failed end notifications count as an ended stream. A pause alone keeps the current candidate.
The player reports one failure per attempt through ``RadioPlayer/eventHandler`` before it advances.

The event reports either one failed candidate or exhaustion of the complete station.
When every candidate fails, ``RadioPlayer/status`` becomes `streamFailed` and playback pauses.

A later call to ``RadioPlayer/play()`` resets an exhausted chain and starts from the first candidate.
Assigning a station also creates a new chain. Observe ``RadioPlayer/currentPlaybackAttempt`` to track changes within the selection.

For a proxy stream, RadioKit checks the HTTP response before it creates the player item.
If the proxy returns an HLS playlist content type, RadioKit passes that type to `AVURLAsset`.

## Network Recovery

RadioKit starts network monitoring with the first playback request.
If the network path becomes unsatisfied during playback, the player pauses without consuming a candidate.

``RadioPlayer/status`` becomes `networkLost`.
When the path recovers, RadioKit requests permission to restart the same candidate.
If the host declines recovery, the status returns to `idle` and the player clears the pending restart.

Calling ``RadioPlayer/pause()`` during an outage cancels automatic recovery.

## Playback Intent

``RadioPlayer/play()`` is idempotent while playback remains requested.
Repeated calls leave the existing request and its permission unchanged.
Use ``RadioPlayer/hasPlaybackIntent`` for a pending or active request.
``RadioPlayer/playback`` can report `playing` during buffering, including a proxy check.
Use ``RadioPlayer/isActuallyPlaying`` to track active listening.

The host can decline a new request or automatic continuation through ``RadioPlayer/playbackContinuationHandler``.
RadioKit checks again after asynchronous work such as a proxy lookup.
Pausing or selecting another station from a handler invalidates the response for the previous request.

Treat ``RadioPlayer/network`` as reachability information, not as proof that a stream endpoint works.

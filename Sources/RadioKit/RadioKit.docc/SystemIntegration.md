# System Integration

Configure Now Playing information, remote commands, background audio, and interruptions.

## Activation Lifecycle

RadioKit activates system integration lazily when ``RadioPlayer/play()`` starts a valid station.
Selecting a station without playing it does not install remote-command targets.

Activation creates Now Playing state, play and pause command handlers, and a network monitor.
On iOS and tvOS, activation also configures the shared audio session for long-form playback.

Pausing does not remove system integration.
Set ``RadioPlayer/station`` to `nil` to remove handlers, clear Now Playing information, and deactivate the iOS or tvOS audio session.

## Now Playing And Commands

Now Playing information starts with the station name and description.
Parsed song metadata replaces those display fields while a song is available.
Downloaded artwork is added when image loading succeeds.
Now Playing follows active listening and shows a paused state while a stream buffers.

RadioKit handles system play, pause, and toggle commands.
On teardown it removes its own targets and disables only commands that it enabled.
The shared ``RadioPlayer`` means these command handlers represent one process-wide playback session.

## iOS And tvOS Background Audio

Enable the Background Modes capability in the host app.
Select Audio, AirPlay, and Picture in Picture.

RadioKit sets `AVAudioSession` to the playback category with the long-form audio policy on iOS and tvOS.
The host app remains responsible for signing, entitlements, and conflicts with other audio-session users.

An interruption suspends listening and defers stream failure handling and network recovery.
RadioKit resumes when the system supplies `shouldResume`, the host permits playback, and the request remains active.
Pausing during the interruption cancels recovery.

## Local Equalization On iOS

When built with Swift 6.4 or later, RadioKit can process local audio on iOS 27 or later.
It first attaches a tap to the audio mix. If no frames arrive during playback, it can retry on a single audio track
that the asset has already loaded. Remote playback and streams that provide no frames can report `unavailable`.
Use `equalizerAvailability` to decide whether to offer controls for the current stream.

## Validation

Lock-screen controls, media keys, interruptions, and background execution depend on system state.
Validate these paths in the host app.
Use a physical iOS device and Apple TV for final background and remote-command checks.

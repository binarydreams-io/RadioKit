# App Group Sync

Share the last station and playing flag with widgets or app extensions.

``RadioGroupSynchronizer`` stores a small playback snapshot in an App Group `UserDefaults` suite.
It exposes the stored station and playing flag through Observation.

## Configure The Suite

Enable the same App Group capability for the app and each extension.
Create a synchronizer with the exact suite identifier, then attach it to the player.

```swift
import RadioKit

@MainActor
func configureSharedPlaybackState() {
  let synchronizer = RadioGroupSynchronizer(
    suiteName: "group.com.example.radio"
  )
  RadioPlayer.shared.groupSynchronizer = synchronizer
}
```

After attachment, the player stores the selected station and the current value of ``RadioPlayer/isActuallyPlaying``.
The flag stays false during startup, buffering, network loss, and audio-session interruptions.
The synchronizer compares each write against the suite and requests a WidgetKit timeline reload only when the stored value changes.

An extension can create its own synchronizer with the same suite name.
Create it when building the timeline to read a fresh snapshot of ``RadioGroupSynchronizer/lastStation`` and ``RadioGroupSynchronizer/isPlaying``.
Observation tracks updates made through that instance. Other processes can change the stored values independently.

## Data Boundary

The synchronizer stores a JSON-encoded ``RadioStation`` and one Boolean value in separate keys.
Concurrent writers can overwrite each other. The two keys have no shared transaction.
It does not share an `AVPlayer`, audio-session state, live metadata, or downloaded artwork.

If the suite name is invalid or unavailable, the synchronizer keeps default values and cannot persist changes.
RadioKit logs encoding and decoding failures without exposing an error property.

# Limitations

- RadioKit supports iOS 17 or later, macOS 14 or later, and tvOS 17 or later. It does not support Linux, Windows, or non-Apple runtimes.
- Live streams depend on remote endpoints, network paths, DNS, TLS, and server behavior that RadioKit does not control.
- `AVPlayer` determines supported codecs, containers, redirects, buffering, and transport behavior. A candidate's `codec` value is informational.
- RadioKit treats the end of a live stream as a failure. A finite file also triggers failover when it ends.
- A player error or 15 seconds of buffering without playback also triggers failover.
- The equalizer requires iOS 27 or later, a Swift 6.4 or later build, local output, and PCM frames from the system audio tap.
  Some streams play without providing frames. This occurred with HLS and continuous MP3 on the iOS 27.2 simulator.
  Check `equalizerAvailability` on the target device and allow playback to continue when it reports `.unavailable`.
- The `isOffline` value is a catalog hint. Direct streams go straight to `AVPlayer`. For a proxy, RadioKit first sends an HTTP GET to identify HLS.
- App Transport Security applies to stream and artwork URLs. The host app owns any exceptions.
- Timed song metadata must contain `Artist - Title`. RadioKit preserves later separators in the title.
- Apple Music enrichment uses the first catalog result. The result can be absent or incorrect.
- `RadioPlayer` is a main-actor singleton. Playback and system media integration are global within the process.
- System integration starts on the first playback request and remains active until the selected station becomes `nil`.
- Remote artwork must use HTTP or HTTPS and cannot contain URL credentials.
- Artwork responses cannot exceed 8 MiB, 4096 pixels per dimension, or 16,777,216 total pixels.
- RadioKit does not block private-network artwork addresses. Platform permissions and host-app network policy still apply.
- The App Group synchronizer stores only the last station and current playing flag. It does not synchronize an audio session.
- Background audio, interruptions, lock-screen controls, and media-key behavior require validation in a signed host app.
- Some iOS background and remote-control behavior can only be validated reliably on a physical device.

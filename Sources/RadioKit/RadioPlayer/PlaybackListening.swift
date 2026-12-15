struct PlaybackListening {
  private(set) var hasStarted = false
  private var didReachMilestone = false
  private var activeSince: ContinuousClock.Instant?
  private var selectionTime: Duration = .zero
  private var accumulatedTime: Duration = .zero

  var isActive: Bool {
    activeSince != nil
  }

  mutating func begin(at now: ContinuousClock.Instant) -> Bool {
    guard activeSince == nil else { return false }
    activeSince = now
    defer { hasStarted = true }
    return !hasStarted
  }

  mutating func stop(at now: ContinuousClock.Instant) {
    let elapsed = activeTime(at: now)
    selectionTime += elapsed
    accumulatedTime += elapsed
    activeSince = nil
  }

  mutating func resetSelection() {
    selectionTime = .zero
    hasStarted = false
    didReachMilestone = false
  }

  func totalTime(at now: ContinuousClock.Instant) -> Duration {
    accumulatedTime + activeTime(at: now)
  }

  func timeUntilMilestone(at now: ContinuousClock.Instant) -> Duration? {
    guard !didReachMilestone else { return nil }
    return max(.zero, .seconds(30) - selectionTime - activeTime(at: now))
  }

  mutating func recordMilestone(at now: ContinuousClock.Instant) -> Bool {
    guard timeUntilMilestone(at: now) == .zero else { return false }
    didReachMilestone = true
    return true
  }

  private func activeTime(at now: ContinuousClock.Instant) -> Duration {
    activeSince.map { max(.zero, $0.duration(to: now)) } ?? .zero
  }
}

extension RadioPlayer {
  func beginListening() {
    guard !listening.isActive, let attempt = currentPlaybackAttempt else { return }
    let now = ContinuousClock.now
    let didStart = listening.begin(at: now)
    publishListeningState()
    if listeningTask == nil, let remaining = listening.timeUntilMilestone(at: now) {
      listeningTask = scheduleForCurrentItem(at: now + remaining) { radio in
        radio.listeningTask = nil
        radio.reportListeningMilestone(attempt: attempt, now: .now)
      }
    }

    let didResume = resumeFactPending
    resumeFactPending = false
    if didStart {
      playbackFactHandler?(.started(attempt))
    } else if didResume {
      playbackFactHandler?(.resumed(attempt))
    }
  }

  func stopListening() {
    guard listening.isActive else { return }
    listeningTask?.cancel()
    listeningTask = nil
    let now = ContinuousClock.now
    listening.stop(at: now)
    publishListeningState()
    if let attempt = currentPlaybackAttempt {
      reportListeningMilestone(attempt: attempt, now: now)
    }
  }

  private func publishListeningState() {
    nowPlaying?.setPlaybackState(isPlaying: isActuallyPlaying)
    groupSynchronizer?.setPlaying(isActuallyPlaying)
  }

  private func reportListeningMilestone(attempt: PlaybackAttempt, now: ContinuousClock.Instant) {
    if listening.recordMilestone(at: now) {
      playbackFactHandler?(.listened30Seconds(attempt))
    }
  }
}

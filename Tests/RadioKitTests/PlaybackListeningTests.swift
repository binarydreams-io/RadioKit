import Testing

@testable import RadioKit

struct PlaybackListeningTests {
  @Test func addsOnlyActiveIntervalsAndRecordsMilestoneOnce() {
    let now = ContinuousClock.now
    var listening = PlaybackListening()

    #expect(listening.begin(at: now) == true)
    listening.stop(at: now + .seconds(12))
    #expect(listening.totalTime(at: now + .seconds(60)) == .seconds(12))
    #expect(listening.begin(at: now + .seconds(60)) == false)
    #expect(listening.recordMilestone(at: now + .seconds(77)) == false)
    #expect(listening.recordMilestone(at: now + .seconds(78)) == true)
    #expect(listening.recordMilestone(at: now + .seconds(79)) == false)

    listening.stop(at: now + .seconds(80))
    listening.resetSelection()
    #expect(listening.begin(at: now + .seconds(120)) == true)
    #expect(listening.recordMilestone(at: now + .seconds(121)) == false)
    #expect(listening.totalTime(at: now + .seconds(121)) == .seconds(33))
  }
}

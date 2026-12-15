import AVFoundation
import Foundation
import MediaPlayer
import Testing

@testable import RadioKit

@MainActor
struct MediaIntegrationTests {
  @Test func removingCommandsPreservesHostState() {
    let center = MPRemoteCommandCenter.shared()
    let commands = [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand]
    let states = commands.map(\.isEnabled)
    let host = center.playCommand.addTarget { _ in .success }
    defer {
      center.playCommand.removeTarget(host)
      for (command, enabled) in zip(commands, states) {
        command.isEnabled = enabled
      }
    }
    center.playCommand.isEnabled = true
    center.pauseCommand.isEnabled = false
    center.togglePlayPauseCommand.isEnabled = true
    let controller = CommandCenter(playAction: { true }, pauseAction: { true }, toggleAction: { true })
    #expect(center.pauseCommand.isEnabled)
    center.togglePlayPauseCommand.isEnabled = false
    controller.invalidate()
    controller.invalidate()
    #expect(center.playCommand.isEnabled)
    #expect(!center.pauseCommand.isEnabled)
    #expect(!center.togglePlayPauseCommand.isEnabled)
  }

  @Test(arguments: [true, false])
  func metadataPrefersTitleOverDescription(acrossGroups: Bool) async throws {
    let description = AVMutableMetadataItem()
    description.identifier = .commonIdentifierDescription
    description.value = "Broadcast" as NSString
    let title = AVMutableMetadataItem()
    title.identifier = .commonIdentifierTitle
    title.value = "Artist - Title" as NSString
    let groups = (acrossGroups ? [[description], [title]] : [[description, title]]).enumerated().map { index, items in
      AVTimedMetadataGroup(
        items: items,
        timeRange: CMTimeRange(start: CMTime(value: Int64(index), timescale: 1), duration: CMTime(value: 1, timescale: 1))
      )
    }
    let values = try await metadataValues(for: groups)
    #expect(values == ["Artist - Title"])
  }

  @Test(arguments: [true, false])
  func metadataRecognizesICYAndUnlabelledSongs(hasICYIdentifier: Bool) async throws {
    let extra = AVMutableMetadataItem()
    extra.value = (hasICYIdentifier ? "Wrong - Song" : "Station") as NSString
    let song = AVMutableMetadataItem()
    if hasICYIdentifier {
      song.identifier = .icyMetadataStreamTitle
    }
    song.value = "Right - Song" as NSString
    let group = AVTimedMetadataGroup(items: [extra, song], timeRange: CMTimeRange(start: .zero, duration: .positiveInfinity))
    let values = try await metadataValues(for: [group])
    #expect(values == ["Right - Song"])
  }

  @Test func aNewMetadataBatchReplacesQueuedValues() async throws {
    let item = AVMutableMetadataItem()
    item.identifier = .commonIdentifierTitle
    item.value = "Old - Song" as NSString
    let group = AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: .zero, duration: .positiveInfinity))
    let values = try await metadataValues(for: [group], [])
    #expect(values == [nil])
  }

  private func metadataValues(for batches: [AVTimedMetadataGroup]...) async throws -> [String?] {
    var values = [String?]()
    let delegate = MetadataOutputDelegate { values.append($0) }
    let output = AVPlayerItemMetadataOutput(identifiers: nil)
    for batch in batches {
      delegate.metadataOutput(output, didOutputTimedMetadataGroups: batch, from: nil)
    }
    try await waitForChange { !values.isEmpty }
    return values
  }
}

import Foundation
import WebShell
import XCTest

/// Replays `fixtures/model-events.json` against Swift `ShellCoordinator` so any drift between
/// the Swift coordinator, the fixture, and the TypeScript lifecycle model fails CI immediately.
final class ModelEventsTests: XCTestCase {
  private struct DestinationRecord: Decodable {
    let id: String
    let path: String
  }

  private struct EventRecord: Decodable {
    let type: String
    let tab: String?
    let url: String?
    let ref: Int?
    let state: String?
    let text: String?
    let keeping: Int?
  }

  private struct ExpectedRecord: Decodable {
    let tab: String
    let epochOrder: [String]
    let commitResults: [Bool]
    let recoveryReason: String
    let recoveryReasons: [String: String]
    let recoveryUrls: [String: String]
  }

  private struct CaseRecord: Decodable {
    let id: Int
    let mode: String
    let events: [EventRecord]
    let expected: ExpectedRecord
  }

  private struct FixtureTable: Decodable {
    let seed: Int
    let origin: String
    let destinations: [DestinationRecord]
    let cases: [CaseRecord]
  }

  private static func modelEventsFixtureURL(from file: String = #filePath) -> URL {
    URL(fileURLWithPath: file)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("fixtures")
      .appendingPathComponent("model-events.json")
  }

  private static func normalizeURL(_ url: URL?) -> String {
    guard let url else { return "null" }
    return url.path.isEmpty ? url.absoluteString + "/" : url.absoluteString
  }

  func test200SeededModelEventsMatchFixture() throws {
    let data = try Data(contentsOf: Self.modelEventsFixtureURL())
    let table = try JSONDecoder().decode(FixtureTable.self, from: data)
    XCTAssertEqual(table.seed, 20261223)
    XCTAssertEqual(table.cases.count, 200)

    let config = try ShellConfig(
      origin: table.origin,
      destinations: table.destinations.map {
        Destination(id: $0.id, title: $0.id, path: $0.path)
      }
    )

    let reasonMap: [String: String] = [
      "active": "active",
      "processTerminated": "process-terminated",
      "cleanViewEvicted": "clean-view-evicted",
      "unsavedWebContentLost": "unsaved-webcontent-lost",
      "draftCapacityRejected": "draft-capacity-rejected",
      "draftCapacityEvicted": "draft-capacity-evicted",
      "loadFailed": "load-failed",
      "shellTornDown": "shell-disposed",
    ]

    for item in table.cases {
      var coordinator = ShellCoordinator(
        config: config,
        mode: item.mode == "shared" ? .sharedWebView : .perTab
      )
      let start = coordinator.begin(
        destinationID: "home",
        url: URL(string: table.origin + "/")!,
        kind: .initial,
        epoch: "e0"
      )!
      _ = coordinator.markReady(transitionID: start.id, epoch: start.epoch)
      _ = coordinator.commit(transitionID: start.id, epoch: start.epoch)

      var handles: [ShellTransition?] = []
      var commitResults: [Bool] = []
      var epochOrder: [String] = []
      var epochRank: [String: Int] = [:]
      var nextRank = 0
      var n = 0

      func recordEpoch(_ epoch: String) {
        guard !epoch.isEmpty else { return }
        if epochRank[epoch] == nil {
          nextRank += 1
          epochRank[epoch] = nextRank
        }
        let tag = "E\(epochRank[epoch]!)"
        if epochOrder.last != tag { epochOrder.append(tag) }
      }
      recordEpoch(coordinator.session(for: coordinator.activeDestinationID)?.epoch ?? "")

      for ev in item.events {
        n += 1
        let transition = ev.ref.flatMap { $0 < handles.count ? handles[$0] : nil }
        switch ev.type {
        case "begin":
          handles.append(
            coordinator.begin(
              destinationID: ev.tab!,
              url: URL(string: ev.url!)!,
              kind: .tabSwitch,
              epoch: "e\(n)"
            )
          )
        case "recover":
          handles.append(
            coordinator.beginRecovery(for: coordinator.activeDestinationID, epoch: "e\(n)")
          )
        case "ready":
          if let transition {
            _ = coordinator.markReady(transitionID: transition.id, epoch: transition.epoch)
          }
        case "commit":
          let ok = transition.map {
            coordinator.commit(transitionID: $0.id, epoch: $0.epoch) == .applied
          } ?? false
          commitResults.append(ok)
          recordEpoch(coordinator.session(for: coordinator.activeDestinationID)?.epoch ?? "")
        case "cancel":
          if let transition {
            _ = coordinator.cancel(transitionID: transition.id, epoch: transition.epoch)
          }
        case "lifecycle":
          let state: ShellLifecycleState =
            ev.state == "active" ? .active : ev.state == "inactive" ? .inactive : .background
          _ = coordinator.setLifecycle(state)
        case "terminate":
          coordinator.handleWebContentProcessTerminated(for: coordinator.activeDestinationID)
        case "focus":
          coordinator.setEditing(true, for: coordinator.activeDestinationID)
        case "saveDraft":
          _ = coordinator.saveDraft(ev.text!, for: ev.tab!)
        case "clearDraft":
          coordinator.clearDraft(for: ev.tab!)
        case "evict":
          _ = coordinator.evictCleanInactive(keeping: ev.keeping!)
        default:
          XCTFail("Unknown fixture event type: \(ev.type)")
        }
      }

      let active = coordinator.activeDestinationID
      var reasons: [String: String] = [:]
      var urls: [String: String] = [:]
      for dest in table.destinations {
        let st = coordinator.recoveryState(for: dest.id)
        reasons[dest.id] = reasonMap[st.reason.rawValue] ?? st.reason.rawValue
        urls[dest.id] = Self.normalizeURL(st.recoveryURL)
      }

      XCTAssertEqual(active, item.expected.tab, "case \(item.id) (\(item.mode)): tab")
      XCTAssertEqual(epochOrder, item.expected.epochOrder, "case \(item.id) (\(item.mode)): epochOrder")
      XCTAssertEqual(commitResults, item.expected.commitResults, "case \(item.id) (\(item.mode)): commitResults")
      XCTAssertEqual(reasons[active], item.expected.recoveryReason, "case \(item.id) (\(item.mode)): recoveryReason")
      XCTAssertEqual(reasons, item.expected.recoveryReasons, "case \(item.id) (\(item.mode)): recoveryReasons")
      XCTAssertEqual(urls, item.expected.recoveryUrls, "case \(item.id) (\(item.mode)): recoveryUrls")
    }
  }
}

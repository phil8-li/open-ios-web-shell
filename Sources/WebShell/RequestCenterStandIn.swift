import Foundation

/// Temporary. It has the exact signatures of the real `RequestCenter` and just enough behavior to
/// test the runtime: `shell.hello`, and drafts in memory without conflicts, limits or storage.
/// Integration deletes this file.
@MainActor final class RequestCenter {
  private let provider: (any RequestProvider)?
  private let options: ShellDraftOptions?
  private weak var host: (any RequestHost)?
  private var stored: [String: DraftRecord] = [:]

  init(
    config: ShellConfig, provider: (any RequestProvider)?, drafts: ShellDraftOptions?,
    host: any RequestHost
  ) {
    self.provider = provider
    self.options = drafts
    self.host = host
  }

  /// Added to the capabilities that the page sees.
  static func capabilities(
    provider: (any RequestProvider)?, drafts: ShellDraftOptions?
  ) -> [String] { (provider == nil ? [] : ["requests"]) + (drafts == nil ? [] : ["drafts"]) }

  /// `body` is what the page posted from a trusted main frame. `document` is the current document
  /// of that web view, or `nil`. Calls `reply` exactly once, now or later, with
  /// `{ ok: true, value }` or `{ ok: false, error: { code, message } }`.
  func receive(
    _ body: Any, from document: RequestDocument?, reply: @escaping @MainActor ([String: Any]) -> Void
  ) {
    let body = body as? [String: Any] ?? [:], params = body["params"] as? [String: Any] ?? [:]
    guard let document, body["epoch"] as? String == document.epoch else { return reply(fail(.staleDocument)) }
    let key = params["key"] as? String ?? ""
    let tab = params["tab"] as? String ?? document.destinationID
    switch body["method"] as? String {
    case "shell.hello":
      guard let now = host?.connect(epoch: document.epoch) else { return reply(fail(.unsupported)) }
      reply(["ok": true, "value": [
        "version": 2, "lifecycle": now.lifecycle.rawValue, "visible": now.isVisible,
        "methods": provider?.methods ?? [],
        "limits": ["messageBytes": 1_114_112, "draftBytes": options?.limits.entryBytes ?? 0, "concurrentRequests": 16],
      ] as [String: Any]])
    case "draft.save" where options != nil:
      let record = save(params["text"] as? String ?? "", tab, key)
      host?.draftChanged(
        record, destinationID: tab, key: key, coversPage: params["clean"] as? Bool ?? false,
        epoch: document.epoch)
      reply(["ok": true, "value": ["status": "saved", "revision": record.revision, "stored": "memory"] as [String: Any]])
    case "draft.load" where options != nil:
      let record = draft(destinationID: tab, key: key)
      reply(["ok": true, "value": [
        "found": record != nil, "revision": record?.revision ?? 0, "text": record?.text ?? "",
        "savedAt": "2026-12-23T00:00:00Z",
      ] as [String: Any]])
    case "draft.remove" where options != nil:
      stored[tab + "\n" + key] = nil
      host?.draftChanged(
        nil, destinationID: tab, key: key, coversPage: params["clean"] as? Bool ?? false,
        epoch: document.epoch)
      reply(["ok": true, "value": ["revision": 0]])
    default: reply(fail(.unsupported))
    }
  }

  /// The document is gone. Cancels its open requests.
  func endDocument(epoch: String) {}

  /// Newest first. Never calls the storage.
  var records: [DraftRecord] { stored.values.sorted { $0.savedAt > $1.savedAt } }
  func draft(destinationID: String, key: String) -> DraftRecord? { stored[destinationID + "\n" + key] }

  /// The host app's own save. It replaces what is stored, and refuses only an oversize text.
  func saveFromHost(_ text: String, destinationID: String, key: String) -> ShellDraftSaveResult {
    let limit = options?.limits.entryBytes ?? 65_536, size = text.utf8.count
    guard size <= limit else {
      return ShellDraftSaveResult(
        saved: false, failure: .oversize, byteCount: size, maxEntryBytes: limit,
        preservedPreviousDraft: draft(destinationID: destinationID, key: key) != nil)
    }
    let record = save(text, destinationID, key)
    host?.draftChanged(record, destinationID: destinationID, key: key, coversPage: false, epoch: nil)
    return ShellDraftSaveResult(saved: true, byteCount: size, maxEntryBytes: limit)
  }

  func removeFromHost(destinationID: String, key: String) {
    stored[destinationID + "\n" + key] = nil
    host?.draftChanged(nil, destinationID: destinationID, key: key, coversPage: false, epoch: nil)
  }

  /// Memory first, then the storage. For sign-out.
  func removeAll() async throws { stored = [:] }

  /// Returns when no write is waiting, or after `seconds`.
  func drain(seconds: Double) async {}

  /// Cancels every request with `closed`. Writes that already started continue.
  func teardown() {}

  private func save(_ text: String, _ tab: String, _ key: String) -> DraftRecord {
    let record = DraftRecord(
      destinationID: tab, key: key, text: text,
      revision: (draft(destinationID: tab, key: key)?.revision ?? 0) + 1, savedAt: Date())
    stored[tab + "\n" + key] = record
    return record
  }
  private func fail(_ code: ShellRequestError.Code) -> [String: Any] {
    ["ok": false, "error": ["code": code.rawValue, "message": "stand-in"]]
  }
}

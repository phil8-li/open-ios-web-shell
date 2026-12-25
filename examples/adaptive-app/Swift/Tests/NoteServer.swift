#if os(macOS)
  import Foundation
  import Network

  /// The web app and its notes on 127.0.0.1, with the same routes as `server.mjs`, plus the faults of the tests.
  /// The ledger is what the tests believe: each text that really replaced a note.
  final class NoteServer: @unchecked Sendable {
    struct Note { let id: String, title: String; var text: String; var version = 1; var savedBy: String? }
    struct Entry { let id: String, note: String, text: String }
    enum Fault: Equatable { case none, breakBeforeSave, holdAnswer, answer(status: Int, outcome: String) }

    private let queue = DispatchQueue(label: "note-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: NWEndpoint.Port = .any
    private var notes: [String: Note] = [:]
    private var order: [String] = []
    private var entries: [Entry] = []
    private var posts = 0
    private var sent: [String] = []
    private var nextFault = Fault.none
    private var delay = 0.0
    private var readDelay = 0.0
    private var scriptDelay = 0.0
    private var brokenScripts = 0
    private let folder: URL

    init() throws {
      folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      let seed = try Data(contentsOf: folder.appendingPathComponent("web/notes.json"))
      for note in try JSONDecoder().decode([[String: String]].self, from: seed) {
        notes[note["id"]!] = Note(id: note["id"]!, title: note["title"]!, text: note["text"]!)
        order.append(note["id"]!)
      }
    }

    var ledger: [Entry] { lock.withLock { entries } }
    var postCount: Int { lock.withLock { posts } }
    var ids: [String] { order }
    /// The id of each save that arrived, also of a save that was not stored.
    var saveIDs: [String] { lock.withLock { sent } }
    func note(_ id: String) -> Note { lock.withLock { notes[id]! } }
    /// For the next save only.
    func fail(with fault: Fault) { lock.withLock { nextFault = fault } }
    /// Seconds before each page.
    func answerPages(after seconds: Double) { lock.withLock { delay = seconds } }
    /// Seconds before each answer about a note.
    func answerReads(after seconds: Double) { lock.withLock { readDelay = seconds } }
    /// Seconds before each script of the pages.
    func answerScripts(after seconds: Double) { lock.withLock { scriptDelay = seconds } }
    /// The next scripts of the pages are missing.
    func breakScripts(_ count: Int) { lock.withLock { brokenScripts = count } }
    /// Another device saves a note.
    func change(_ id: String, to text: String) {
      lock.withLock {
        notes[id]!.text = text
        notes[id]!.version += 1
        notes[id]!.savedBy = "another-device"
      }
    }

    /// Starts to listen, always on the same port, so the origin stays.
    @discardableResult
    func start() async throws -> String {
      let parameters = NWParameters.tcp
      parameters.allowLocalEndpointReuse = true
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
      let listener = try NWListener(using: parameters)
      listener.newConnectionHandler = { [weak self] connection in
        guard let self else { return connection.cancel() }
        connection.start(queue: self.queue)
        self.read(connection, Data())
      }
      let isReady: Bool = await withCheckedContinuation { ready in
        listener.stateUpdateHandler = { state in
          switch state {
          case .ready: listener.stateUpdateHandler = nil; ready.resume(returning: true)
          case .failed, .cancelled: listener.stateUpdateHandler = nil; ready.resume(returning: false)
          default: break
          }
        }
        listener.start(queue: queue)
      }
      guard isReady, let bound = listener.port else { throw URLError(.cannotConnectToHost) }
      port = bound
      self.listener = listener
      return "http://127.0.0.1:\(bound.rawValue)"
    }

    /// Nobody can connect any more: the device is offline.
    func stop() async {
      guard let listener else { return }
      self.listener = nil
      await withCheckedContinuation { done in
        listener.stateUpdateHandler = { if case .cancelled = $0 { listener.stateUpdateHandler = nil; done.resume() } }
        listener.cancel()
      }
    }

    private func read(_ connection: NWConnection, _ before: Data) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isDone, _ in
        guard let self else { return connection.cancel() }
        let all = before + (data ?? Data())
        guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
          return isDone ? connection.cancel() : self.read(connection, all)
        }
        let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
        let length = head.lowercased().components(separatedBy: "content-length: ").dropFirst().first
          .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
        guard all.count - end.upperBound >= length else {
          return isDone ? connection.cancel() : self.read(connection, all)
        }
        let words = head.split(separator: " ", maxSplits: 2).map(String.init)
        guard words.count == 3 else { return connection.cancel() }
        let path = String(words[1].prefix { $0 != "?" })
        if words[0] == "POST" { self.save(path, all[end.upperBound...], connection) } else { self.get(path, connection) }
      }
    }

    private func get(_ path: String, _ connection: NWConnection) {
      let name = path.split(separator: "/").last.map(String.init) ?? ""
      if path == "/api/notes" {
        let all = lock.withLock { order.map { json(notes[$0]!) } }
        return send(200, "application/json", try! JSONSerialization.data(withJSONObject: all), connection)
      }
      if path.hasPrefix("/api/notes/") {
        guard let note = lock.withLock({ notes[name] }) else { return send(404, "text/plain", Data(), connection) }
        return send(200, "application/json", try! JSONSerialization.data(withJSONObject: json(note)), connection,
          after: lock.withLock { readDelay })
      }
      let packages = folder.appendingPathComponent("node_modules/@phil8-li")
      let isPage = path == "/settings" || path == "/notes" || path.hasPrefix("/notes/")
      let file: URL
      if isPage { file = folder.appendingPathComponent(path == "/settings" ? "web/settings.html" : "web/notes.html") }
      else if path.hasPrefix("/app/") { file = folder.appendingPathComponent("web/\(name)") }
      else if path.hasPrefix("/lib/shell/") { file = packages.appendingPathComponent("open-ios-web-shell/dist/\(name)") }
      else { file = packages.appendingPathComponent("open-design-system/css/\(name)") }
      let isBroken = lock.withLock { () -> Bool in
        guard name == "note.js", brokenScripts > 0 else { return false }
        brokenScripts -= 1
        return true
      }
      if isBroken { return send(404, "text/plain", Data(), connection) }
      guard let body = try? Data(contentsOf: file) else { return send(404, "text/plain", Data(), connection) }
      let types = ["html": "text/html; charset=utf-8", "css": "text/css", "js": "text/javascript"]
      let wait = lock.withLock { isPage ? delay : name == "note.js" ? scriptDelay : 0 }
      send(200, types[file.pathExtension] ?? "text/plain", body, connection, after: wait)
    }

    private func save(_ path: String, _ body: Data, _ connection: NWConnection) {
      let fault = lock.withLock { () -> Fault in
        posts += 1
        defer { nextFault = .none }
        return nextFault
      }
      let save = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
      if let id = save?["id"] as? String { lock.withLock { sent.append(id) } }
      if case .answer(let status, let outcome) = fault {  // It stores nothing.
        return send(status, "application/json", Data(#"{"outcome":"\#(outcome)","version":99}"#.utf8), connection)
      }
      guard fault != .breakBeforeSave, let save, let id = save["id"] as? String,
        let base = save["base"] as? Int, let text = save["text"] as? String,
        let key = path.split(separator: "/").last.map(String.init)
      else { return connection.cancel() }
      let answer = lock.withLock { () -> [String: Any]? in
        guard let note = notes[key] else { return nil }
        if note.savedBy == id { return ["outcome": "saved", "version": note.version] }
        guard base == note.version else { return ["outcome": "changed", "version": note.version] }
        notes[key]!.text = text
        notes[key]!.version += 1
        notes[key]!.savedBy = id
        entries.append(Entry(id: id, note: key, text: text))
        return ["outcome": "saved", "version": note.version + 1]
      }
      guard let answer else { return send(404, "text/plain", Data(), connection) }
      if fault == .holdAnswer { return }  // The note is saved, and nobody hears it.
      send(200, "application/json", try! JSONSerialization.data(withJSONObject: answer), connection)
    }

    private func json(_ note: Note) -> [String: Any] {
      ["id": note.id, "title": note.title, "text": note.text, "version": note.version,
        "savedBy": note.savedBy as Any? ?? NSNull()]
    }

    private func send(_ status: Int, _ type: String, _ body: Data, _ connection: NWConnection, after seconds: Double = 0) {
      let head = "HTTP/1.1 \(status) Status\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\n"
        + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
      queue.asyncAfter(deadline: .now() + seconds) {
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
      }
    }
  }
#endif

import Foundation
import Network

/// A page server on 127.0.0.1 for tests that need a real `WKWebView`. One answer for each
/// connection, no keep-alive, GET only. Never use it outside tests.
final class LoopbackServer: @unchecked Sendable {
  struct Reply: Sendable {
    var status = 200
    var type: String? = "text/html; charset=utf-8"
    var headers: [String: String] = [:]
    var body = ""
    /// Seconds to wait before the answer.
    var delay = 0.0
    /// Ends the connection without an answer, which is an error for each version of WebKit.
    var isCut = false
    /// Promises more than `body` and ends the connection after these seconds, so the load fails when
    /// the page is on screen already.
    var breaksAfter: Double?
    /// Called on the server queue once the response bytes have been handed to the connection.
    var onSent: (@Sendable () -> Void)? = nil

    func didSend(error: Error?) {
      if error == nil { onSent?() }
    }
  }

  private let listener: NWListener
  private let queue = DispatchQueue(label: "loopback-server")
  private let answer: @Sendable (_ path: String, _ headers: [String: String]) -> Reply

  /// `answer` gets the path with its query and runs on a private queue.
  convenience init(answer: @escaping @Sendable (_ path: String) -> Reply) throws {
    try self.init { path, _ in answer(path) }
  }

  /// `handling` gets the path with its query and lowercased request headers on a private queue.
  init(handling: @escaping @Sendable (_ path: String, _ headers: [String: String]) -> Reply) throws {
    self.answer = handling
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
  }

  /// Returns the origin, for example `http://127.0.0.1:49152`.
  func start() async throws -> String {
    listener.newConnectionHandler = { [weak self] in self?.serve($0) }
    let port: NWEndpoint.Port? = await withCheckedContinuation { ready in
      listener.stateUpdateHandler = { [listener] state in
        switch state {
        case .ready: listener.stateUpdateHandler = nil; ready.resume(returning: listener.port)
        case .failed, .cancelled: listener.stateUpdateHandler = nil; ready.resume(returning: nil)
        default: break
        }
      }
      listener.start(queue: queue)
    }
    guard let port else { throw URLError(.cannotConnectToHost) }
    return "http://127.0.0.1:\(port.rawValue)"
  }

  func stop() { listener.cancel() }

  private func serve(_ connection: NWConnection) {
    connection.start(queue: queue)
    read(connection, Data())
  }

  private func read(_ connection: NWConnection, _ before: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isDone, _ in
      guard let self else { return connection.cancel() }
      let all = before + (data ?? Data())
      guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
        return isDone || all.count > 65_536 ? connection.cancel() : self.read(connection, all)
      }
      let raw = String(decoding: all[..<end.lowerBound], as: UTF8.self)
      let lines = raw.components(separatedBy: "\r\n")
      let line = lines.first ?? ""
      let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
      var requestHeaders: [String: String] = [:]
      for headerLine in lines.dropFirst() {
        guard let colon = headerLine.firstIndex(of: ":") else { continue }
        let key = headerLine[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let value = headerLine[headerLine.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        requestHeaders[key] = value
      }
      let reply = self.answer(path, requestHeaders)
      var head = "HTTP/1.1 \(reply.status) Status\r\n"
      if let type = reply.type { head += "Content-Type: \(type)\r\n" }
      for (name, value) in reply.headers { head += "\(name): \(value)\r\n" }
      let hasBody = reply.status != 204 && reply.status != 304
      if hasBody {
        let length = reply.body.utf8.count + (reply.breaksAfter == nil ? 0 : 1_000_000)
        head += "Content-Length: \(length)\r\n"
      }
      head += "Connection: close\r\n\r\n"
      let bytes = Data((hasBody ? head + reply.body : head).utf8)
      self.queue.asyncAfter(deadline: .now() + reply.delay) {
        guard !reply.isCut else { return connection.cancel() }
        connection.send(
          content: bytes,
          completion: .contentProcessed { [queue = self.queue] error in
            reply.didSend(error: error)
            queue.asyncAfter(deadline: .now() + (reply.breaksAfter ?? 0)) { connection.cancel() }
          })
      }
    }
  }
}

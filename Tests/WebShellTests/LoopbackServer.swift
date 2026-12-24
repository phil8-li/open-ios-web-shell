import Foundation
import Network

/// A page server on 127.0.0.1 for tests that need a real `WKWebView`. One answer for each
/// connection, no keep-alive, GET only. Never use it outside tests.
final class LoopbackServer: @unchecked Sendable {
  struct Reply: Sendable {
    var status = 200
    var type = "text/html; charset=utf-8"
    var headers: [String: String] = [:]
    var body = ""
    /// Seconds to wait before the answer.
    var delay = 0.0
    /// Ends the connection without an answer, which is an error for each version of WebKit.
    var isCut = false
    /// Promises more than `body` and ends the connection after these seconds, so the load fails when
    /// the page is on screen already.
    var breaksAfter: Double?
  }

  private let listener: NWListener
  private let queue = DispatchQueue(label: "loopback-server")
  private let answer: @Sendable (_ path: String) -> Reply

  /// `answer` gets the path with its query and runs on a private queue.
  init(answer: @escaping @Sendable (_ path: String) -> Reply) throws {
    self.answer = answer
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
      let line = String(decoding: all[..<end.lowerBound], as: UTF8.self).split(separator: "\r\n").first ?? ""
      let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
      let reply = self.answer(path)
      var head = "HTTP/1.1 \(reply.status) Status\r\nContent-Type: \(reply.type)\r\n"
      for (name, value) in reply.headers { head += "\(name): \(value)\r\n" }
      let length = reply.body.utf8.count + (reply.breaksAfter == nil ? 0 : 1_000_000)
      head += "Content-Length: \(length)\r\nConnection: close\r\n\r\n"
      let bytes = Data((head + reply.body).utf8)
      self.queue.asyncAfter(deadline: .now() + reply.delay) {
        guard !reply.isCut else { return connection.cancel() }
        connection.send(
          content: bytes,
          completion: .contentProcessed { [queue = self.queue] _ in
            queue.asyncAfter(deadline: .now() + (reply.breaksAfter ?? 0)) { connection.cancel() }
          })
      }
    }
  }
}

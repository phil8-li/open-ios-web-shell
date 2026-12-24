import Foundation

/// Answers `client.request(method, params)` from a page. The shell lists `methods` to the page,
/// checks the sender, limits the number of open requests and sends exactly one reply.
public protocol RequestProvider: Sendable {
  /// Names such as `"share"`. Names that start with `shell.` or `draft.` are ignored.
  var methods: [String] { get }
  /// The methods that a hidden tab or an inactive app may also call. Others get `inactive`.
  var backgroundMethods: [String] { get }
  /// Runs in its own task. The task is cancelled when the page cancels, the user leaves the page
  /// or the shell ends. Throw a `ShellRequestError` to choose the code; any other error is `failed`.
  @MainActor func respond(to request: ShellRequest) async throws -> any Encodable & Sendable
}

extension RequestProvider {
  public var backgroundMethods: [String] { [] }
}

public struct ShellRequest: Equatable, Sendable {
  /// Unique among the open requests of one document.
  public let id: String
  public let method: String
  public let destinationID: String
  /// The page that asked.
  public let url: URL
  /// A JSON object, `{}` when the page sent none.
  public let params: Data

  public init(id: String, method: String, destinationID: String, url: URL, params: Data) {
    self.id = id
    self.method = method
    self.destinationID = destinationID
    self.url = url
    self.params = params
  }

  public func decode<T: Decodable>(_ type: T.Type) throws -> T {
    do { return try JSONDecoder().decode(type, from: params) } catch {
      throw ShellRequestError(.invalid, "The parameters of \"\(method)\" are not valid.")
    }
  }
}

public struct ShellRequestError: Error, Equatable, Sendable {
  public enum Code: String, Sendable {
    case staleDocument = "stale-document"
    case notConnected = "not-connected"
    case unsupported, invalid
    case tooLarge = "too-large"
    case busy, inactive, cancelled, timeout, failed, closed
  }
  public let code: Code
  /// Goes to the page. Say what happened and what to do. Leave private data out.
  public let message: String

  public init(_ code: Code, _ message: String) {
    self.code = code
    self.message = message
  }
}

/// Sizes in UTF-8 bytes. Values outside the ranges are moved to the nearest limit.
public struct DraftLimits: Equatable, Sendable {
  public let entryBytes: Int
  public let totalBytes: Int
  public let entries: Int

  public init(entryBytes: Int = 65_536, totalBytes: Int = 1_048_576, entries: Int = 100) {
    self.entryBytes = min(max(1, entryBytes), 1_048_576)
    self.totalBytes = min(max(self.entryBytes, totalBytes), 16_777_216)
    self.entries = min(max(5, entries), 1_000)
  }
}

/// A storage problem. It names the draft and never contains its text.
public struct DraftStorageFailure: Equatable, Sendable {
  public enum Operation: String, Sendable { case load, save, remove }
  public let operation: Operation
  /// `nil` for `load`.
  public let destinationID: String?
  public let key: String?
  public let message: String

  public init(operation: Operation, destinationID: String?, key: String?, message: String) {
    self.operation = operation
    self.destinationID = destinationID
    self.key = key
    self.message = message
  }
}

/// Lets pages save drafts in the app. Set it on `ShellOptions.drafts`.
public struct ShellDraftOptions: Sendable {
  /// `nil` keeps drafts in memory only.
  public var storage: (any DraftPersistence)?
  public var limits: DraftLimits
  /// Seconds after the last save when `load` drops a draft. `nil` keeps it.
  public var expiresAfter: TimeInterval?
  public var storageFailed: (@MainActor @Sendable (DraftStorageFailure) -> Void)?

  public init(
    storage: (any DraftPersistence)? = nil, limits: DraftLimits = DraftLimits(),
    expiresAfter: TimeInterval? = nil,
    storageFailed: (@MainActor @Sendable (DraftStorageFailure) -> Void)? = nil
  ) {
    self.storage = storage
    self.limits = limits
    self.expiresAfter = expiresAfter
    self.storageFailed = storageFailed
  }
}

// MARK: - Between the runtime and the request center (internal)

/// The document on screen in one web view, as the runtime sees it when a message arrives.
struct RequestDocument: Equatable, Sendable {
  let epoch: String
  let url: URL
  /// The tab that the document serves now.
  let destinationID: String
  /// A shared web view may name any tab in `draft.*`; a per-tab web view only its own.
  let isShared: Bool
  /// The handshake finished with version 2.
  let isConnected: Bool
  let isVisible: Bool
  let lifecycle: ShellLifecycleState
}

@MainActor protocol RequestHost: AnyObject {
  /// `shell.hello`. Finishes the handshake of the current document, also after a timeout, and may
  /// be called again. Returns the new facts, or `nil` when version 2 is not possible.
  func connect(epoch: String) -> RequestDocument?
  /// A draft changed. `record` is `nil` after a remove. `coversPage` is what the page said with
  /// `clean`: it holds no other unsaved text. `epoch` is `nil` when the host app made the change.
  func draftChanged(
    _ record: DraftRecord?, destinationID: String, key: String, coversPage: Bool, epoch: String?)
}

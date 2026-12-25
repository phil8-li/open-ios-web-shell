import Foundation
import WebKit
import WebShell

/// The app around the notes: two tabs, a folder for drafts and one method for the page. It uses only the public API
/// of `WebShell`. `NotesApp` puts it on screen on iOS, and the tests run it on macOS.
struct NotesHost {
  /// The web app and its server, for example `https://notes.example`.
  let origin: String
  /// Where drafts live. Use one folder for each account.
  let drafts: URL
  var isLoopbackAllowed = false
  /// Told about a draft that could not be read or written. It never gets the text.
  var storageFailed: @MainActor @Sendable (DraftStorageFailure) -> Void = { _ in }

  func config() throws -> ShellConfig {
    try ShellConfig(
      origin: origin,
      destinations: [
        Destination(id: "notes", title: "Notes", path: "/notes", symbolName: "note.text"),
        Destination(id: "settings", title: "Settings", path: "/settings", symbolName: "gearshape"),
      ],
      allowLoopback: isLoopbackAllowed)
  }

  func options() -> ShellOptions {
    var options = ShellOptions(bridgeProvider: NotesBridge())
    // A note may have 50,000 characters. In Chinese or emoji that is up to 200,000 bytes.
    options.drafts = ShellDraftOptions(
      storage: FileDraftStorage(directory: drafts),
      limits: DraftLimits(entryBytes: 262_144, totalBytes: 2_097_152),
      storageFailed: storageFailed)
    options.requestProvider = SaveNote(origin: origin)
    options.recoversAutomatically = true
    // The settings page keeps its choices in local storage, so they need a store that lasts.
    options.websiteDataStore = { .default() }
    return options
  }
}

struct NotesBridge: BridgeProvider {
  let capabilities = ["navigation", "viewport", "lifecycle", "chrome"]
}

/// `note.save`: sends one note to the server and says what happened. It never tries twice by itself.
///
/// The id of the save comes from the page, which keeps it in the draft. The id of the `ShellRequest` cannot do this:
/// it starts again on each page. The server answers a second try of the same id with the first result.
struct SaveNote: RequestProvider {
  let methods = ["note.save"]
  let origin: String

  struct Save: Codable, Sendable {
    let id: String
    let note: String
    let base: Int
    let text: String
  }

  struct Answer: Codable, Sendable {
    /// `saved`, `changed` (the server has a newer text) or `not-sent` (no connection was possible).
    let outcome: String
    var version: Int?
  }

  @MainActor func respond(to request: ShellRequest) async throws -> any Encodable & Sendable {
    let save = try request.decode(Save.self)
    // The page gives a name, not an address.
    guard save.note.wholeMatch(of: /[a-z0-9-]{1,64}/) != nil,
      let url = URL(string: "\(origin)/api/notes/\(save.note)")
    else { throw ShellRequestError(.invalid, "There is no note with this name.") }
    var post = URLRequest(url: url, timeoutInterval: 15)
    post.httpMethod = "POST"
    post.httpBody = try JSONEncoder().encode(save)
    post.setValue("application/json", forHTTPHeaderField: "Content-Type")
    do {
      let (body, response) = try await URLSession.shared.data(for: post)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw ShellRequestError(.failed, "The server did not accept the note.")
      }
      return try JSONDecoder().decode(Answer.self, from: body)
    } catch let error as URLError where Self.neverSent.contains(error.code) {
      return Answer(outcome: "not-sent")
    }
  }

  /// No connection was made, so the server cannot have the note. After any other error it may have it.
  private static let neverSent: Set<URLError.Code> = [
    .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
    .dataNotAllowed, .internationalRoamingOff,
  ]
}

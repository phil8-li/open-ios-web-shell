import Foundation
import SwiftUI
import UIKit
import WebKit
import WebShell

@main
struct Demo: App {
  var body: some Scene {
    WindowGroup {
      DemoRootView()
    }
  }
}

private struct DemoSheetRequest: Identifiable, Sendable {
  let id: String
  let title: String
  let message: String
  let destinationID: String
  let detents: [SheetDetent]
}

private struct PendingSafariPrompt: Identifiable, Sendable {
  let id = UUID()
  let url: URL
  let destinationID: String
}

@MainActor
private final class DemoShellHolder: ObservableObject {
  @Published var sharedWebView = false
  #if DEBUG
    @Published var enableBridge = true
  #else
    @Published var enableBridge = false
  #endif
  @Published var activeSheet: DemoSheetRequest?
  @Published var pendingSafari: PendingSafariPrompt?
  @Published var notice: String?
  weak var shell: WebShellController?
}

private struct DemoBridgeProvider: BridgeProvider {
  var capabilities: [String] {
    ["navigation", "viewport", "insets", "lifecycle", "chrome", "haptics", "sheet", "requests", "drafts"]
  }
}

private struct DemoHapticProvider: HapticProvider {
  @MainActor
  func requestHaptic(_ style: HapticStyle, destinationID: String) {
    switch style {
    case .light:
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
    case .medium:
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    case .heavy:
      UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    case .selection:
      UISelectionFeedbackGenerator().selectionChanged()
    case .success:
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    case .warning:
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
    case .error:
      UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
  }
}

private struct DemoSheetProvider: SheetProvider {
  let onRequest: @MainActor @Sendable (DemoSheetRequest) -> Void

  private static let allowlist: [String: (title: String, message: String)] = [
    "quick-actions": (
      "Quick actions",
      "Presented from an allowlisted opaque sheet ID. IDs are never treated as URLs."
    ),
    "note-info": (
      "Note info",
      "Notes drafts save to this device in Application Support when the bridge is enabled. No account or network sync is used."
    ),
    "task-filters": (
      "Task filters",
      "Offline checklist filter placeholder for verifying native sheet presentation."
    ),
    "settings-about": (
      "About Field Workspace",
      "Offline 5-destination demo for Open iOS Web Shell (MIT)."
    ),
  ]

  @MainActor
  func requestSheet(id: String, detents: [SheetDetent], destinationID: String) {
    guard let entry = Self.allowlist[id] else { return }
    onRequest(
      DemoSheetRequest(
        id: id,
        title: entry.title,
        message: entry.message,
        destinationID: destinationID,
        detents: detents
      )
    )
  }
}

private struct DemoNavigationProvider: NavigationProvider {
  let onExternalPrompt: @MainActor @Sendable (PendingSafariPrompt) -> Void
  let onTextLost: @MainActor @Sendable (String) -> Void

  func didRequestExternalURL(_ url: URL, destinationID: String) {
    promptIfSupported(url: url, destinationID: destinationID)
  }

  func didRefuseNavigation(_ refusal: NavigationRefusal) {
    guard let url = refusal.url else { return }
    switch refusal.reason {
    case .untrustedOrigin, .externalScheme, .download, .newWindow:
      guard refusal.isUserTap else { return }
      promptIfSupported(url: url, destinationID: refusal.destinationID)
    case .httpStatus, .unsupportedType, .deniedByHost, .unansweredTabChange:
      break
    }
  }

  func didLosePage(_ state: ShellRecoveryState) {
    guard state.reason == .unsavedWebContentLost else { return }
    Task { @MainActor in onTextLost(state.destinationID) }
  }

  private func promptIfSupported(url: URL, destinationID: String) {
    guard let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel"
    else { return }
    let prompt = PendingSafariPrompt(url: url, destinationID: destinationID)
    Task { @MainActor in
      onExternalPrompt(prompt)
    }
  }
}

private struct DemoRequestProvider: RequestProvider {
  private struct ShareParams: Decodable, Sendable {
    let text: String
  }

  private struct ShareReply: Encodable, Sendable {
    let shared: Bool
  }

  @MainActor
  private final class ShareContinuationBox {
    var continuation: CheckedContinuation<ShareReply, Error>?

    func resume(returning reply: ShareReply) {
      guard let c = continuation else { return }
      continuation = nil
      c.resume(returning: reply)
    }

    func resume(throwing error: Error) {
      guard let c = continuation else { return }
      continuation = nil
      c.resume(throwing: error)
    }
  }

  let presenter: @MainActor @Sendable () -> UIViewController?

  var methods: [String] { ["share"] }

  @MainActor
  func respond(to request: ShellRequest) async throws -> any Encodable & Sendable {
    guard request.method == "share" else {
      throw ShellRequestError(.unsupported, "Method \"\(request.method)\" is not supported by Demo.")
    }
    let params = try request.decode(ShareParams.self)
    let trimmed = params.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw ShellRequestError(.invalid, "Write some text before sharing.")
    }
    guard let host = presenter(), host.view.window != nil else {
      throw ShellRequestError(.inactive, "No active view controller is on screen to present the share sheet.")
    }
    guard host.presentedViewController == nil else {
      throw ShellRequestError(.busy, "Another sheet is already open; dismiss it before sharing.")
    }
    let box = ShareContinuationBox()
    let activity = UIActivityViewController(activityItems: [params.text], applicationActivities: nil)
    if let popover = activity.popoverPresentationController {
      popover.sourceView = host.view
      popover.sourceRect = CGRect(
        x: host.view.bounds.midX,
        y: host.view.bounds.midY,
        width: 1,
        height: 1
      )
    }
    let reply: ShareReply = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ShareReply, Error>) in
        box.continuation = continuation
        activity.completionWithItemsHandler = { _, completed, _, _ in
          Task { @MainActor in
            box.resume(returning: ShareReply(shared: completed))
          }
        }
        host.present(activity, animated: true)
      }
    } onCancel: {
      Task { @MainActor in
        if host.presentedViewController === activity {
          activity.dismiss(animated: false)
        }
        box.resume(throwing: CancellationError())
      }
    }
    return reply
  }
}

@MainActor
private struct DemoRootView: View {
  @StateObject private var holder = DemoShellHolder()

  /// For the UI tests.
  private static let isBridgeOff = ProcessInfo.processInfo.arguments.contains("-NoBridge")

  private var originConfig: (origin: String, allowLoopback: Bool, allowsDemoBridge: Bool) {
    #if DEBUG
      let args = ProcessInfo.processInfo.arguments
      if let idx = args.firstIndex(of: "-DemoOrigin"), idx + 1 < args.count {
        let candidate = args[idx + 1]
        if let parsed = URL(string: candidate), parsed.host == "127.0.0.1" {
          return (candidate, true, true)
        }
      }
      return ("http://127.0.0.1:8080", true, true)
    #else
      // https://example.org is a placeholder, not a host-controlled origin.
      // Keep the demo bridge disabled until replaced with an origin you control.
      return ("https://example.org", false, false)
    #endif
  }

  var body: some View {
    #if DEBUG
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains("-PlainWebView") {
        PlainWebView(url: URL(string: originConfig.origin)!, hasBars: arguments.contains("bars"))
          .ignoresSafeArea()
      } else {
        shellBody
      }
    #else
      shellBody
    #endif
  }

  @ViewBuilder private var shellBody: some View {
    let config = originConfig
    VStack(spacing: 0) {
      // A menu and not a segmented control: its text follows the text size, and each control is at
      // least 44 points high.
      HStack(spacing: 12) {
        Menu {
          Picker("Shell mode", selection: $holder.sharedWebView) {
            Text("Per-Tab").tag(false)
            Text("Shared").tag(true)
          }
        } label: {
          Label(holder.sharedWebView ? "Shared" : "Per-Tab", systemImage: "chevron.up.chevron.down")
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Shell mode")
        .accessibilityValue(holder.sharedWebView ? "Shared" : "Per-Tab")
        .accessibilityIdentifier("demo-mode-picker")

        Spacer(minLength: 8)

        Toggle(isOn: $holder.enableBridge) { Text("Bridge").frame(minHeight: 44) }
          .fixedSize()
          .disabled(!config.allowsDemoBridge)
          .accessibilityIdentifier("demo-bridge-toggle")
      }
      .foregroundStyle(.primary)
      .padding(.horizontal, 12)
      .padding(.vertical, 4)
      .background(Color(uiColor: .secondarySystemBackground))

      if let notice = holder.notice {
        Text(notice)
          .font(.footnote)
          .foregroundStyle(.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .background(Color(uiColor: .tertiarySystemBackground))
      }

      Divider()

      ShellContainer(
        origin: config.origin,
        allowLoopback: config.allowLoopback,
        sharedWebView: holder.sharedWebView,
        enableBridge: holder.enableBridge && config.allowsDemoBridge && !Self.isBridgeOff,
        holder: holder
      )
      .id("\(config.origin)-\(holder.sharedWebView)-\(holder.enableBridge && config.allowsDemoBridge)")
      .ignoresSafeArea(edges: .bottom)
    }
    .onOpenURL { url in
      if let target = resolveIncomingURL(url, origin: config.origin) {
        holder.shell?.openDeepLink(target)
      }
    }
    .sheet(item: $holder.activeSheet) { request in
      NavigationStack {
        ScrollView {
          VStack(spacing: 12) {
            Text(request.message)
              .font(.body)
              .multilineTextAlignment(.center)
            Text("Destination: \(request.destinationID)")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity)
          .padding(20)
        }
        .navigationTitle(request.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
              holder.activeSheet = nil
            }
            .accessibilityIdentifier("demo-sheet-done")
          }
        }
      }
      .presentationDetents(detentSet(for: request.detents))
      .presentationDragIndicator(.visible)
    }
    .alert(
      "Open in Safari?",
      isPresented: Binding(
        get: { holder.pendingSafari != nil },
        set: { if !$0 { holder.pendingSafari = nil } }
      ),
      presenting: holder.pendingSafari
    ) { prompt in
      Button("Open in Safari") {
        let url = prompt.url
        holder.pendingSafari = nil
        UIApplication.shared.open(url)
      }
      Button("Cancel", role: .cancel) {
        holder.pendingSafari = nil
      }
    } message: { prompt in
      Text(prompt.url.absoluteString)
    }
  }

  private func detentSet(for detents: [SheetDetent]) -> Set<PresentationDetent> {
    let mapped = detents.map { detent -> PresentationDetent in
      switch detent {
      case .medium: return .medium
      case .large: return .large
      }
    }
    return mapped.isEmpty ? [.medium] : Set(mapped)
  }

  private func resolveIncomingURL(_ url: URL, origin: String) -> URL? {
    let scheme = url.scheme?.lowercased()
    if scheme == "http" || scheme == "https" {
      return url
    }
    #if DEBUG
      guard scheme == "webshell-demo",
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        components.host == "open"
      else { return nil }
      let pathMap: [String: String] = [
        "/home": "/",
        "/guide": "/guide.html",
        "/notes": "/notes.html",
        "/tasks": "/tasks.html",
        "/settings": "/settings.html",
      ]
      guard let mapped = pathMap[components.path] else { return nil }
      return URL(string: origin + mapped)
    #else
      return nil
    #endif
  }
}

@MainActor
private struct ShellContainer: UIViewControllerRepresentable {
  let origin: String
  let allowLoopback: Bool
  let sharedWebView: Bool
  let enableBridge: Bool
  let holder: DemoShellHolder

  private static let destinations: [Destination] = [
    .init(id: "home", title: "Home", path: "/", symbolName: "house"),
    .init(id: "guide", title: "Guide", path: "/guide.html", symbolName: "book"),
    .init(id: "notes", title: "Notes", path: "/notes.html", symbolName: "note.text"),
    .init(id: "tasks", title: "Tasks", path: "/tasks.html", symbolName: "checkmark.circle"),
    .init(id: "settings", title: "Settings", path: "/settings.html", symbolName: "gearshape"),
  ]

  private static func draftsDirectory() -> URL? {
    guard let support = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first else {
      return nil
    }
    return support.appendingPathComponent("WebShellDemoDrafts", isDirectory: true)
  }

  func makeUIViewController(context: Context) -> UITabBarController {
    do {
      let config = try ShellConfig(
        origin: origin,
        destinations: Self.destinations,
        allowLoopback: allowLoopback
      )
      var options = ShellOptions(sharedWebView: sharedWebView)
      let titles = Dictionary(uniqueKeysWithValues: Self.destinations.map { ($0.id, $0.title) })
      options.navigationProvider = DemoNavigationProvider(
        onExternalPrompt: { [weak holder] prompt in holder?.pendingSafari = prompt },
        onTextLost: { [weak holder] id in
          holder?.notice = "The system closed the page of \(titles[id] ?? id). Text that was not saved is gone."
        })
      if enableBridge {
        options.bridgeProvider = DemoBridgeProvider()
        options.hapticProvider = DemoHapticProvider()
        options.sheetProvider = DemoSheetProvider { [weak holder] request in
          holder?.activeSheet = request
        }
        options.requestProvider = DemoRequestProvider { [weak holder] in
          holder?.shell
        }
        let storage: (any DraftPersistence)? = Self.draftsDirectory().map {
          FileDraftStorage(directory: $0)
        }
        options.drafts = ShellDraftOptions(
          storage: storage,
          storageFailed: { [weak holder] failure in
            holder?.notice = "Draft storage \(failure.operation.rawValue) failed: \(failure.message)"
          }
        )
      }
      let controller = makeWebShell(config, options: options)
      #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NoPopGestures") {
          turnOffPopGestures(controller)
        }
      #endif
      holder.shell = controller as? WebShellController
      return controller
    } catch {
      return makeFallbackController(message: error.localizedDescription)
    }
  }

  #if DEBUG
    /// Only for the swipe comparison of the UI tests. iOS 26 has a second pop gesture, which the SDK of
    /// Xcode 16 does not name.
    private func turnOffPopGestures(_ controller: UITabBarController) {
      for case let page as UINavigationController in controller.viewControllers ?? [] {
        page.loadViewIfNeeded()
        page.interactivePopGestureRecognizer?.isEnabled = false
        let name = "interactiveContentPopGestureRecognizer"
        if page.responds(to: NSSelectorFromString(name)) {
          (page.value(forKey: name) as? UIGestureRecognizer)?.isEnabled = false
        }
      }
    }
  #endif

  func updateUIViewController(_ controller: UITabBarController, context: Context) {}

  static func dismantleUIViewController(_ controller: UITabBarController, coordinator: ()) {
    (controller as? WebShellController)?.teardown()
  }

  private func makeFallbackController(message: String) -> UITabBarController {
    let fallback = UITabBarController()
    let notice = UIViewController()
    notice.view.backgroundColor = .systemBackground
    let label = UILabel()
    label.text = message
    label.font = UIFont.preferredFont(forTextStyle: .body)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textAlignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false
    notice.view.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: notice.view.layoutMarginsGuide.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: notice.view.layoutMarginsGuide.trailingAnchor),
      label.centerYAnchor.constraint(equalTo: notice.view.centerYAnchor),
    ])
    fallback.viewControllers = [notice]
    return fallback
  }
}

#if DEBUG
  /// The same pages without the shell: a web view of WebKit that fills the screen, or one between the
  /// bars of UIKit. The UI tests swipe here too, to tell a fault of the shell from one of the test.
  private struct PlainWebView: UIViewControllerRepresentable {
    let url: URL
    let hasBars: Bool

    func makeUIViewController(context: Context) -> UIViewController {
      let web = WKWebView()
      web.allowsBackForwardNavigationGestures = true
      web.load(URLRequest(url: url))
      let page = UIViewController()
      web.translatesAutoresizingMaskIntoConstraints = false
      page.view.addSubview(web)
      let area = page.view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        web.topAnchor.constraint(equalTo: area.topAnchor),
        web.bottomAnchor.constraint(equalTo: area.bottomAnchor),
        web.leadingAnchor.constraint(equalTo: area.leadingAnchor),
        web.trailingAnchor.constraint(equalTo: area.trailingAnchor),
      ])
      guard hasBars else { return page }
      page.title = "Plain"
      let tabs = UITabBarController()
      tabs.viewControllers = [UINavigationController(rootViewController: page)]
      return tabs
    }

    func updateUIViewController(_ page: UIViewController, context: Context) {}
  }
#endif

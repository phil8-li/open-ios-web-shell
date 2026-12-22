import Foundation
import SwiftUI
import UIKit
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

@MainActor
private final class DemoShellHolder: ObservableObject {
  @Published var activeSheet: DemoSheetRequest?
  weak var shell: WebShellController?
}

private struct DemoBridgeProvider: BridgeProvider {
  var capabilities: [String] {
    ["navigation", "viewport", "insets", "lifecycle", "chrome", "haptics", "sheet"]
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
      "Drafts live only in page memory. No account or persistent storage is used."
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

@MainActor
private struct DemoRootView: View {
  @StateObject private var holder = DemoShellHolder()
  @State private var sharedWebView = false
  @State private var enableBridge = false

  private var originConfig: (origin: String, allowLoopback: Bool, allowsDemoBridge: Bool) {
    #if DEBUG
      return ("http://127.0.0.1:8080", true, true)
    #else
      // https://example.org is a placeholder, not a host-controlled origin.
      // Keep the demo bridge disabled until replaced with an origin you control.
      return ("https://example.org", false, false)
    #endif
  }

  var body: some View {
    let config = originConfig
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Picker("Shell mode", selection: $sharedWebView) {
          Text("Per-Tab").tag(false)
          Text("Shared").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 180)
        .accessibilityLabel("Shell mode")

        Spacer(minLength: 8)

        Toggle("Bridge", isOn: $enableBridge)
          .labelsHidden()
          .disabled(!config.allowsDemoBridge)
          .accessibilityLabel("Enable opt-in bridge")
        Text("Bridge")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Color(uiColor: .secondarySystemBackground))

      Divider()

      ShellContainer(
        origin: config.origin,
        allowLoopback: config.allowLoopback,
        sharedWebView: sharedWebView,
        enableBridge: enableBridge && config.allowsDemoBridge,
        holder: holder
      )
      .id("\(sharedWebView)-\(enableBridge && config.allowsDemoBridge)")
      .ignoresSafeArea(edges: .bottom)
    }
    .onOpenURL { url in
      if let target = resolveIncomingURL(url, origin: config.origin) {
        holder.shell?.openDeepLink(target)
      }
    }
    .sheet(item: $holder.activeSheet) { request in
      VStack(spacing: 12) {
        Text(request.title)
          .font(.headline)
        Text(request.message)
          .font(.body)
          .multilineTextAlignment(.center)
        Text("Destination: \(request.destinationID)")
          .font(.footnote)
          .foregroundStyle(.secondary)
        Button("Done") {
          holder.activeSheet = nil
        }
        .buttonStyle(.borderedProminent)
      }
      .padding(20)
      .presentationDetents(detentSet(for: request.detents))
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
    .init(id: "home", title: "Home", path: "/"),
    .init(id: "guide", title: "Guide", path: "/guide.html"),
    .init(id: "notes", title: "Notes", path: "/notes.html"),
    .init(id: "tasks", title: "Tasks", path: "/tasks.html"),
    .init(id: "settings", title: "Settings", path: "/settings.html"),
  ]

  func makeUIViewController(context: Context) -> UITabBarController {
    do {
      let config = try ShellConfig(
        origin: origin,
        destinations: Self.destinations,
        allowLoopback: allowLoopback
      )
      var options = ShellOptions(sharedWebView: sharedWebView)
      if enableBridge {
        options.bridgeProvider = DemoBridgeProvider()
        options.hapticProvider = DemoHapticProvider()
        options.sheetProvider = DemoSheetProvider { [weak holder] request in
          holder?.activeSheet = request
        }
      }
      let controller = makeWebShell(config, options: options)
      holder.shell = controller as? WebShellController
      return controller
    } catch {
      return makeFallbackController(message: error.localizedDescription)
    }
  }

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

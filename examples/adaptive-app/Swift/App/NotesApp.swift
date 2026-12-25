#if os(iOS)
  import SwiftUI
  import WebShell

  @main struct NotesApp: App {
    var body: some Scene {
      WindowGroup { Shell().ignoresSafeArea() }
    }
  }

  private struct Shell: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UITabBarController {
      // `node server.mjs` serves this address on the Mac of the simulator. A release needs your HTTPS origin.
      let host = NotesHost(
        origin: "http://127.0.0.1:5184",
        drafts: .applicationSupportDirectory.appending(path: "drafts"),
        isLoopbackAllowed: true)
      do { return makeWebShell(try host.config(), options: host.options()) } catch {
        fatalError(error.localizedDescription)  // A wrong origin or tab is a mistake in this file.
      }
    }

    func updateUIViewController(_ shell: UITabBarController, context: Context) {}

    static func dismantleUIViewController(_ shell: UITabBarController, coordinator: ()) {
      (shell as? WebShellController)?.teardown()
    }
  }
#endif

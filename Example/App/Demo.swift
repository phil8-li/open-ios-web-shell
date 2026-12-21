import SwiftUI
import UIKit
import WebShell

@main
struct Demo: App {
  var body: some Scene { WindowGroup { Tabs() } }
}

struct Tabs: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> UITabBarController {
    #if DEBUG
      let origin = "http://127.0.0.1:8080"
      let allowLoopback = true
    #else
      let origin = "https://example.org"
      let allowLoopback = false
    #endif
    do {
      let config = try ShellConfig(
        origin: origin,
        destinations: [
          .init(id: "home", title: "Home", path: "/"),
          .init(id: "guide", title: "Guide", path: "/guide.html"),
        ],
        allowLoopback: allowLoopback
      )
      return makeWebShell(config)
    } catch {
      let fallback = UITabBarController()
      let notice = UIViewController()
      notice.view.backgroundColor = .systemBackground
      let label = UILabel()
      label.text = error.localizedDescription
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
  func updateUIViewController(_ controller: UITabBarController, context: Context) {}
}

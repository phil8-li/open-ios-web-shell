import SwiftUI
import UIKit
import WebShell

@main
struct Demo: App {
  var body: some Scene { WindowGroup { Tabs() } }
}

struct Tabs: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> UITabBarController {
    let config = try! ShellConfig(
      origin: "http://127.0.0.1:8080",
      destinations: [
        .init(id: "home", title: "Home", path: "/"),
        .init(id: "guide", title: "Guide", path: "/guide.html"),
      ],
      allowLoopback: true
    )
    return makeWebShell(config)
  }
  func updateUIViewController(_ controller: UITabBarController, context: Context) {}
}

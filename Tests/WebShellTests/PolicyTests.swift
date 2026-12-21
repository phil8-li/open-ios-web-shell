import Foundation
import WebShell
import XCTest

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private struct BlockingNavigationProvider: NavigationProvider {
  let blockedPathPrefix: String
  func shouldAllowNavigation(_ context: NavigationContext) -> Bool {
    !context.url.path.hasPrefix(blockedPathPrefix)
  }
}

private struct AlwaysAllowNavigationProvider: NavigationProvider {
  func shouldAllowNavigation(_ context: NavigationContext) -> Bool { true }
}

final class PolicyTests: XCTestCase {
  let tab = Destination(id: "home", title: "Home", path: "/")
  let guide = Destination(id: "guide", title: "Guide", path: "/guide")

  func testNavigation() throws {
    let config = try ShellConfig(origin: "https://example.org", destinations: [tab])
    XCTAssertEqual(config.webOrigin, WebOrigin("https://example.org", debug: false))
    XCTAssertTrue(config.permits(URL(string: "https://example.org/read?q=2")!))
    XCTAssertTrue(config.permits(URL(string: "https://example.org:443/read?q=2")!))
    XCTAssertTrue(config.permits(URL(string: "HTTPS://EXAMPLE.ORG:443/read")!))
    for target in [
      "https://example.org.evil.org", "https://example.org:8443", "https://user@example.org",
      "http://example.org", "javascript:alert(1)", "about:blank",
    ] {
      XCTAssertFalse(config.permits(URL(string: target)!))
    }
  }

  func testRejectUnsafeConfig() {
    for origin in [
      "http://localhost:8000", "https://127.0.0.1", "https://example.org/",
      "https://user@example.org", "https://example.org:443", "https://intranet",
      "https://192.168.1.1",
    ] {
      XCTAssertThrowsError(try ShellConfig(origin: origin, destinations: [tab])) { error in
        XCTAssertEqual(error as? ShellConfig.Invalid, .origin)
        XCTAssertNotNil((error as? LocalizedError)?.errorDescription)
      }
    }
    XCTAssertThrowsError(try ShellConfig(origin: "https://example.org", destinations: [tab, tab])) {
      error in
      XCTAssertEqual(error as? ShellConfig.Invalid, .destinations)
      XCTAssertNotNil((error as? LocalizedError)?.errorDescription)
    }
    for path in ["//other.org", "a", "/\\other.org"] {
      XCTAssertThrowsError(
        try ShellConfig(
          origin: "https://example.org", destinations: [.init(id: "x", title: "X", path: path)]))
    }
  }

  func testDemo() throws {
    let config = try ShellConfig(
      origin: "http://127.0.0.1:8080", destinations: [tab], allowLoopback: true)
    XCTAssertTrue(config.permits(URL(string: "http://127.0.0.1:8080/guide.html")!))
    XCTAssertFalse(config.permits(URL(string: "http://127.0.0.1:9000/guide.html")!))
  }

  func testNavigationActionAndRedirectChains() throws {
    let config = try ShellConfig(origin: "https://example.org", destinations: [tab, guide])
    XCTAssertEqual(
      NavigationPolicy.action(
        url: URL(string: "https://example.org/guide"),
        targetFrameIsNil: false,
        config: config
      ),
      .allow
    )
    XCTAssertEqual(
      NavigationPolicy.action(
        url: URL(string: "https://example.org:443/guide"),
        targetFrameIsNil: false,
        config: config
      ),
      .allow
    )
    XCTAssertEqual(
      NavigationPolicy.action(
        url: URL(string: "https://example.org/guide"),
        targetFrameIsNil: true,
        config: config
      ),
      .cancel(.missingTargetFrame)
    )
    XCTAssertEqual(
      NavigationPolicy.action(url: nil, targetFrameIsNil: false, config: config),
      .cancel(.missingURL)
    )
    XCTAssertEqual(
      NavigationPolicy.action(
        url: URL(string: "https://evil.example/phish"),
        targetFrameIsNil: false,
        config: config
      ),
      .cancel(.untrustedOrigin)
    )

    // Multi-hop redirect chains
    XCTAssertEqual(
      NavigationPolicy.redirectChain(
        [
          URL(string: "https://example.org/login"),
          URL(string: "https://example.org:443/callback"),
          URL(string: "https://example.org/home"),
        ],
        config: config
      ),
      .allow
    )
    XCTAssertEqual(
      NavigationPolicy.redirectChain(
        [
          URL(string: "https://example.org/out"),
          URL(string: "https://foreign.example/bounce"),
        ],
        config: config
      ),
      .cancel(.untrustedOrigin)
    )
    XCTAssertEqual(
      NavigationPolicy.redirectChain(
        [
          URL(string: "https://foreign.example/start"),
          URL(string: "https://example.org/home"),
        ],
        config: config
      ),
      .cancel(.untrustedOrigin)
    )
  }

  func testMainFrameAndSubframeResponses() throws {
    let config = try ShellConfig(origin: "https://example.org", destinations: [tab])

    // Allowed 2xx, 3xx, explicit :443, and non-HTTP same-origin response
    for (url, status) in [
      ("https://example.org/home", Optional(200)),
      ("https://example.org:443/home", Optional(200)),
      ("https://example.org/cached", Optional(304)),
      ("https://example.org/redirect-body", Optional(302)),
      ("https://example.org/cached-synthetic", nil),
    ] {
      let decision = NavigationPolicy.response(
        url: URL(string: url),
        statusCode: status,
        canShowMIME: true,
        isMainFrame: true,
        config: config
      )
      XCTAssertEqual(decision, .allow)
      XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: decision, isMainFrame: true))
    }

    // Main-frame 4xx/5xx, unsupported MIME, and foreign final response fail the page
    let notFound = NavigationPolicy.response(
      url: URL(string: "https://example.org/missing"),
      statusCode: 404,
      canShowMIME: true,
      isMainFrame: true,
      config: config
    )
    XCTAssertEqual(notFound, .cancel(.httpStatus(404)))
    XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: notFound, isMainFrame: true))

    let serverError = NavigationPolicy.response(
      url: URL(string: "https://example.org/boom"),
      statusCode: 500,
      canShowMIME: true,
      isMainFrame: true,
      config: config
    )
    XCTAssertEqual(serverError, .cancel(.httpStatus(500)))
    XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: serverError, isMainFrame: true))

    let badMIME = NavigationPolicy.response(
      url: URL(string: "https://example.org/file.bin"),
      statusCode: 200,
      canShowMIME: false,
      isMainFrame: true,
      config: config
    )
    XCTAssertEqual(badMIME, .cancel(.unsupportedMIME))
    XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: badMIME, isMainFrame: true))

    let foreignMain = NavigationPolicy.response(
      url: URL(string: "https://other.org/page"),
      statusCode: 200,
      canShowMIME: true,
      isMainFrame: true,
      config: config
    )
    XCTAssertEqual(foreignMain, .cancel(.untrustedOrigin))
    XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: foreignMain, isMainFrame: true))

    // Subframe failures cancel the subframe without replacing the main frame with Retry UI
    let foreignSubframe = NavigationPolicy.response(
      url: URL(string: "https://other.org/embed"),
      statusCode: 200,
      canShowMIME: true,
      isMainFrame: false,
      config: config
    )
    XCTAssertEqual(foreignSubframe, .cancel(.untrustedOrigin))
    XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: foreignSubframe, isMainFrame: false))

    let subframe500 = NavigationPolicy.response(
      url: URL(string: "https://example.org/frame"),
      statusCode: 500,
      canShowMIME: true,
      isMainFrame: false,
      config: config
    )
    XCTAssertEqual(subframe500, .cancel(.httpStatus(500)))
    XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: subframe500, isMainFrame: false))
  }

  func testIgnorableNavigationErrorsAndRetryURL() throws {
    let config = try ShellConfig(origin: "https://example.org", destinations: [tab, guide])
    XCTAssertTrue(
      NavigationPolicy.isIgnorableNavigationError(
        domain: NSURLErrorDomain, code: NSURLErrorCancelled))
    XCTAssertFalse(
      NavigationPolicy.isIgnorableNavigationError(
        domain: "CustomDomain", code: NSURLErrorCancelled))
    XCTAssertTrue(
      NavigationPolicy.isIgnorableNavigationError(
        domain: NavigationPolicy.webKitErrorDomain,
        code: NavigationPolicy.frameLoadInterruptedByPolicyChangeCode))
    XCTAssertFalse(
      NavigationPolicy.isIgnorableNavigationError(
        domain: NavigationPolicy.webKitErrorDomain, code: 101))

    let start = URL(string: "https://example.org/")!
    let draft = URL(string: "https://example.org/draft/42")!
    let guideURL = URL(string: "https://example.org/guide")!
    let foreign = URL(string: "https://evil.org/")!

    XCTAssertEqual(
      NavigationPolicy.retryURL(
        currentURL: draft, lastCommittedURL: guideURL, startURL: start, config: config),
      draft
    )
    XCTAssertEqual(
      NavigationPolicy.retryURL(
        currentURL: nil, lastCommittedURL: draft, startURL: start, config: config),
      draft
    )
    XCTAssertEqual(
      NavigationPolicy.retryURL(
        currentURL: foreign, lastCommittedURL: draft, startURL: start, config: config),
      draft
    )
    XCTAssertEqual(
      NavigationPolicy.retryURL(
        currentURL: foreign, lastCommittedURL: foreign, startURL: start, config: config),
      start
    )

    XCTAssertTrue(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "https://example.org/guide")!,
        to: URL(string: "https://example.org/guide#section-2")!
      )
    )
    XCTAssertTrue(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "https://example.org/guide#section-1")!,
        to: URL(string: "https://example.org/guide#section-2")!
      )
    )
    // Reloading or re-navigating to the exact same URL+fragment must rotate epoch/bootstrap
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "https://example.org/guide#section-2")!,
        to: URL(string: "https://example.org/guide#section-2")!
      )
    )
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "https://example.org/guide")!,
        to: URL(string: "https://example.org/guide#section-2")!,
        isReload: true
      )
    )
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "https://example.org/guide")!,
        to: URL(string: "https://example.org/guide#section-2")!,
        isReload: false,
        hasActiveSession: false
      )
    )
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "https://example.org/guide")!,
        to: URL(string: "https://example.org/other#section-2")!
      )
    )
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "https://example.org/guide")!,
        to: URL(string: "https://example.org/guide")!
      )
    )

    let fragmentURL = URL(string: "https://example.org/guide#section-2")!
    XCTAssertEqual(
      NavigationPolicy.retryURL(
        currentURL: fragmentURL, lastCommittedURL: draft, startURL: start, config: config),
      fragmentURL
    )
  }

  func testNavigationProviderCannotBypassOriginTrust() throws {
    let config = try ShellConfig(origin: "https://example.org", destinations: [tab])
    let allowAll = AlwaysAllowNavigationProvider()
    XCTAssertEqual(
      NavigationPolicy.action(
        url: URL(string: "https://foreign.org/"),
        targetFrameIsNil: false,
        isMainFrame: true,
        destinationID: "home",
        config: config,
        provider: allowAll
      ),
      .cancel(.untrustedOrigin)
    )

    let blockAdmin = BlockingNavigationProvider(blockedPathPrefix: "/admin")
    XCTAssertEqual(
      NavigationPolicy.action(
        url: URL(string: "https://example.org/admin/users"),
        targetFrameIsNil: false,
        isMainFrame: true,
        destinationID: "home",
        config: config,
        provider: blockAdmin
      ),
      .cancel(.providerDenied)
    )
    XCTAssertEqual(
      NavigationPolicy.action(
        url: URL(string: "https://example.org/guide"),
        targetFrameIsNil: false,
        isMainFrame: true,
        destinationID: "home",
        config: config,
        provider: blockAdmin
      ),
      .allow
    )
  }
}

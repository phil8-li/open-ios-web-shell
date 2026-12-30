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

  func testAllowedOriginsExtendTheAllowlistExactly() throws {
    let config = try ShellConfig(
      origin: "https://example.org", destinations: [tab],
      allowedOrigins: ["https://login.example.org", "https://login.example.org", "https://example.org"])
    let login = try XCTUnwrap(WebOrigin("https://login.example.org", debug: false))
    XCTAssertEqual(config.allowedOrigins, [login])
    XCTAssertTrue(config.permits(URL(string: "https://example.org/")!))
    XCTAssertTrue(config.permits(URL(string: "https://login.example.org/start")!))
    for raw in [
      "https://other.example.org/", "https://login.example.org:8443/",
      "https://user@login.example.org/", "http://login.example.org/",
    ] {
      XCTAssertFalse(config.permits(URL(string: raw)!), raw)
    }
    XCTAssertThrowsError(
      try ShellConfig(
        origin: "https://example.org", destinations: [tab], allowedOrigins: ["https://*.example.org"])
    ) { XCTAssertEqual($0 as? ShellConfig.Invalid, .origin) }
    XCTAssertEqual(
      try ShellConfig(origin: "https://example.org", destinations: [tab]).allowedOrigins, [])
  }

  func testSameDocumentHistoryAndNormalizedURLs() {
    let base = URL(string: "https://example.org/guide")!
    let section = URL(string: "https://example.org/guide#s2")!
    XCTAssertTrue(
      NavigationPolicy.isSameDocumentNavigation(from: section, to: base, isBackForward: true))
    XCTAssertFalse(NavigationPolicy.isSameDocumentNavigation(from: section, to: base))
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(from: base, to: base, isBackForward: true))
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(
        from: section, to: base, hasActiveSession: false, isBackForward: true))
    XCTAssertTrue(
      NavigationPolicy.isSameDocumentNavigation(
        from: URL(string: "HTTPS://EXAMPLE.ORG:443/guide")!, to: section))
    for raw in [
      "https://example.org:8443/guide", "https://example.org/Guide", "https://example.org/guide?q=1",
      "http://example.org/guide",
    ] {
      XCTAssertFalse(
        NavigationPolicy.isSameDocumentNavigation(from: URL(string: raw)!, to: section), raw)
    }
  }

  func testPopupsNeverCreateAWindow() throws {
    let config = try ShellConfig(origin: "https://example.org", destinations: [tab])
    let trusted = URL(string: "https://example.org/terms")!
    let external = URL(string: "https://other.example/page")!
    XCTAssertEqual(
      NavigationPolicy.popup(url: trusted, config: config, allowSameOriginInPlace: true),
      .loadInPlace(trusted))
    XCTAssertEqual(
      NavigationPolicy.popup(url: trusted, config: config, allowSameOriginInPlace: false),
      .cancel(.missingTargetFrame))
    for allow in [true, false] {
      XCTAssertEqual(
        NavigationPolicy.popup(url: external, config: config, allowSameOriginInPlace: allow),
        .externalToHost(external))
      XCTAssertEqual(
        NavigationPolicy.popup(url: nil, config: config, allowSameOriginInPlace: allow),
        .cancel(.missingURL))
      for raw in [
        "about:blank", "javascript:alert(1)", "data:text/html,x", "http://other.example/",
        "https://user:pass@other.example/", "https://192.168.1.1/", "file:///etc/hosts",
      ] {
        XCTAssertEqual(
          NavigationPolicy.popup(
            url: URL(string: raw), config: config, allowSameOriginInPlace: allow),
          .cancel(.untrustedOrigin), raw)
      }
    }
  }

  func testDeepLinksMatchWholePathSegments() throws {
    let nested = Destination(id: "nested", title: "Nested", path: "/guide/advanced/")
    let config = try ShellConfig(
      origin: "https://example.org", destinations: [tab, guide, nested])
    for (raw, id) in [
      ("https://example.org", "home"), ("https://example.org/", "home"),
      ("https://example.org/guide", "guide"), ("https://example.org/guide/", "guide"),
      ("https://example.org/guide/x?y=1#z", "guide"), ("https://example.org/guides", "home"),
      ("https://example.org/guide/advanced", "nested"),
      ("https://example.org/guide/advanced/1", "nested"),
      ("https://example.org/guide/advancedx", "guide"),
      ("https://example.org/guide/caf%C3%A9?next=/a/../b//c", "guide"),
    ] {
      let match = NavigationPolicy.deepLinkDestination(for: URL(string: raw)!, config: config)
      XCTAssertEqual(match?.id, id, raw)
    }
    for raw in [
      "https://evil.example/guide", "https://example.org/guide/../settings",
      "https://example.org/guide/%2e%2e/settings", "https://example.org/./guide",
      "https://example.org//guide", "https://example.org/guide%2Fx",
      "https://example.org/guide%5Cx", "https://example.org/guide/%00",
    ] {
      XCTAssertNil(
        NavigationPolicy.deepLinkDestination(for: URL(string: raw)!, config: config), raw)
    }
    let withoutRoot = try ShellConfig(origin: "https://example.org", destinations: [guide])
    XCTAssertNil(
      NavigationPolicy.deepLinkDestination(
        for: URL(string: "https://example.org/other")!, config: withoutRoot))
  }

  func testEmbeddedFramesMayLoadWhatATrustedPageWrites() throws {
    let config = try ShellConfig(
      origin: "https://example.org",
      destinations: [Destination(id: "home", title: "Home", path: "/")])
    let allowed = [
      "https://example.org/frame", "about:srcdoc", "about:srcdoc#part", "ABOUT:blank",
      "about:blank?x", "about:srcdoc%23part", "about:blank%3Fx#part", "blob:https://example.org/6f0b6a34-0000",
    ]
    let refused = [
      "https://foreign.example/", "about:config", "about:srcdocs", "about:srcdoc%2Fx", "blob:null/6f0b6a34",
      "blob:https://foreign.example/6f0b6a34", "blob:https://example.org@foreign.example/x",
      "data:text/html,x", "javascript:alert(1)", "file:///etc/hosts", "mailto:a@example.org",
    ]
    for raw in allowed {
      XCTAssertTrue(NavigationPolicy.subframe(url: URL(string: raw), config: config).isAllowed, raw)
    }
    for raw in refused {
      XCTAssertEqual(
        NavigationPolicy.subframe(url: URL(string: raw), config: config),
        .cancel(.untrustedOrigin), raw)
    }
    XCTAssertEqual(NavigationPolicy.subframe(url: nil, config: config), .cancel(.missingURL))
    // The main frame keeps the strict rule.
    XCTAssertFalse(
      NavigationPolicy.action(
        url: URL(string: "about:srcdoc"), targetFrameIsNil: false, config: config
      ).isAllowed)
  }

  func testDestinationSymbolIsOptional() throws {
    let json = #"[{"id":"a","title":"A","path":"/"},{"id":"b","title":"B","path":"/b","symbolName":"gear"}]"#
    let tabs = try JSONDecoder().decode([Destination].self, from: Data(json.utf8))
    XCTAssertEqual(tabs[0], Destination(id: "a", title: "A", path: "/"))
    XCTAssertEqual(tabs[1], Destination(id: "b", title: "B", path: "/b", symbolName: "gear"))
    XCTAssertEqual(ShellTexts().retry, "Page unavailable. Retry")
  }

  func testNoContentResponseDoesNotPresentFailureAndKeepsStandardResponsesUnchanged() throws {
    let config = try ShellConfig(
      origin: "https://example.org", destinations: [tab],
      allowedOrigins: ["https://login.example.org"])

    // Trusted 204 responses end the navigation without presenting a failure screen, regardless of MIME or frame.
    for (raw, canShowMIME, isMainFrame) in [
      ("https://example.org/action", false, true),
      ("https://example.org/action", true, true),
      ("https://example.org:443/action", false, true),
      ("https://login.example.org/ping", false, true),
      ("https://example.org/frame", false, false),
      ("https://example.org/frame", true, false),
    ] {
      let decision = NavigationPolicy.response(
        url: URL(string: raw),
        statusCode: 204,
        canShowMIME: canShowMIME,
        isMainFrame: isMainFrame,
        config: config
      )
      XCTAssertEqual(decision, .cancel(.httpStatus(204)), "\(raw) mime=\(canShowMIME) main=\(isMainFrame)")
      XCTAssertFalse(
        NavigationPolicy.shouldPresentFailure(for: decision, isMainFrame: isMainFrame),
        "\(raw) mime=\(canShowMIME) main=\(isMainFrame)")
    }

    // Untrusted and missing-URL 204 responses still fail closed with origin/URL errors first.
    for canShowMIME in [false, true] {
      let foreignMain = NavigationPolicy.response(
        url: URL(string: "https://other.example/action"),
        statusCode: 204,
        canShowMIME: canShowMIME,
        isMainFrame: true,
        config: config
      )
      XCTAssertEqual(foreignMain, .cancel(.untrustedOrigin))
      XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: foreignMain, isMainFrame: true))

      let foreignSub = NavigationPolicy.response(
        url: URL(string: "https://other.example/frame"),
        statusCode: 204,
        canShowMIME: canShowMIME,
        isMainFrame: false,
        config: config
      )
      XCTAssertEqual(foreignSub, .cancel(.untrustedOrigin))
      XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: foreignSub, isMainFrame: false))

      let missingMain = NavigationPolicy.response(
        url: nil,
        statusCode: 204,
        canShowMIME: canShowMIME,
        isMainFrame: true,
        config: config
      )
      XCTAssertEqual(missingMain, .cancel(.missingURL))
      XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: missingMain, isMainFrame: true))

      let missingSub = NavigationPolicy.response(
        url: nil,
        statusCode: 204,
        canShowMIME: canShowMIME,
        isMainFrame: false,
        config: config
      )
      XCTAssertEqual(missingSub, .cancel(.missingURL))
      XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: missingSub, isMainFrame: false))
    }

    // Standard 2xx/3xx/non-HTTP responses remain allowed.
    for status in [Optional(200), Optional(201), Optional(206), Optional(302), Optional(304), nil] {
      let decision = NavigationPolicy.response(
        url: URL(string: "https://example.org/page"),
        statusCode: status,
        canShowMIME: true,
        isMainFrame: true,
        config: config
      )
      XCTAssertEqual(decision, .allow, "status=\(String(describing: status))")
      XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: decision, isMainFrame: true))
    }

    // Non-204 unshowable MIME and error statuses preserve existing cancellation and failure behavior.
    for status in [200, 304, 404] {
      let badMIME = NavigationPolicy.response(
        url: URL(string: "https://example.org/file"),
        statusCode: status,
        canShowMIME: false,
        isMainFrame: true,
        config: config
      )
      XCTAssertEqual(badMIME, .cancel(.unsupportedMIME), "status=\(status)")
      XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: badMIME, isMainFrame: true))
    }
    for status in [199, 404, 500] {
      let mainErr = NavigationPolicy.response(
        url: URL(string: "https://example.org/err"),
        statusCode: status,
        canShowMIME: true,
        isMainFrame: true,
        config: config
      )
      XCTAssertEqual(mainErr, .cancel(.httpStatus(status)))
      XCTAssertTrue(NavigationPolicy.shouldPresentFailure(for: mainErr, isMainFrame: true))

      let subErr = NavigationPolicy.response(
        url: URL(string: "https://example.org/err"),
        statusCode: status,
        canShowMIME: true,
        isMainFrame: false,
        config: config
      )
      XCTAssertEqual(subErr, .cancel(.httpStatus(status)))
      XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: subErr, isMainFrame: false))
    }
  }
}

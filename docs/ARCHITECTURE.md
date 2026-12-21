# Architecture

## Source of truth

Start in `Sources/WebShell/`, `Example/App/`, and `src/index.ts`:

- [WebOrigin.swift](../Sources/WebShell/WebOrigin.swift) — Canonical HTTPS (and debug-only loopback HTTP) origin parsing and effective-port comparison.
- [ShellConfig.swift](../Sources/WebShell/ShellConfig.swift) — Trusted origin + destination configuration (`webOrigin`, `permits(_:)`, `Invalid: LocalizedError`).
- [NavigationPolicy.swift](../Sources/WebShell/NavigationPolicy.swift) — Platform-neutral navigation action, redirect chain, main-frame/subframe response, cancellation-error, and retry-URL policy.
- [BridgeProtocol.swift](../Sources/WebShell/BridgeProtocol.swift) — Platform-neutral v1/v2 version negotiation, JSON-safe bootstrap script generation, and `BridgeSession` (epoch, monotonic `seq`, `"navigated"` ack, timeout fallback).
- [Providers.swift](../Sources/WebShell/Providers.swift) — Opt-in `ShellOptions`, `BridgeProvider`, `ThemeProvider` (`ShellTheme`), and `NavigationProvider` (`NavigationContext`).
- [WebShell.swift](../Sources/WebShell/WebShell.swift) — iOS-only `makeWebShell(_:)` and `makeWebShell(_:options:)` UIKit/WKWebView shell (per-tab or opt-in shared WebView).
- [src/index.ts](../src/index.ts) — TypeScript bridge validation, v1/v2 negotiation, capability & monotonic sequence enforcement, handshake timeout controller with web fallback, `"navigated"` acknowledgement, and `isValidOrigin` parity helper.

The demo (`Example/App/Demo.swift`) does not inject a bridge and guards loopback HTTP under `#if DEBUG`.

## Consumer boundary

The app owns its trusted origin, message injection, account storage and routing. JavaScript checks cannot establish native trust. Native `NavigationPolicy` always runs before any opt-in `NavigationProvider`.

## Composition

[Open Design System](https://github.com/phil8-li/open-design-system) — Optional theme tokens must not become a requirement for a web host.

Treat the exported contract as the integration point. Keep optional adapters separate from the core. A breaking change needs a migration example and a way to read existing data.

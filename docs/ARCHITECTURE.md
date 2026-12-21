# Architecture

## Source of truth

Start in Sources/WebShell, Example/App, src/index.ts.

The Swift package supports separate tab histories. The optional TypeScript entry validates a supplied iOS bridge, document epoch, tab IDs, menu actions, lifecycle and insets. The demo does not inject a bridge.

## Consumer boundary

The app owns its trusted origin, message injection, account storage and routing. JavaScript checks cannot establish native trust.

## Composition

[Open Design System](https://github.com/phil8-li/open-design-system) — Optional theme tokens must not become a requirement for a web host.

Treat the exported contract as the integration point. Keep optional adapters separate from the core. A breaking change needs a migration example and a way to read existing data.

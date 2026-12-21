# Product requirements

## User outcome

A student writes a draft, switches to a guide, returns, and retries after the web process ends. No stale message may change the selected page.

## Acceptance criteria

- **Compatibility** — Reject invalid origins, unknown destinations, old document epochs, non-finite insets and missing capabilities. Test both redirects and final main-frame responses.
- **Interaction and failure** — Add an opt-in shared WebView mode. Require navigation acknowledgement and Web fallback on handshake timeout. Test IME composition, keyboard insets and restored focus on a real phone.
- **Independent use** — The app owns its trusted origin, message injection, account storage and routing. JavaScript checks cannot establish native trust.
- **Distribution** — Verify a minimal example from the shipped artifact in a clean directory. Document inputs, outputs, errors and how callers recover.

## Quality target

Add opt-in native theme and navigation providers. Verify four combinations of old/new web and native clients.

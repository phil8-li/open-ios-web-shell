# Working on Open iOS Web Shell

Read [the handoff](docs/HANDOFF.md) before editing. Start with Sources/WebShell, Example/App, src/index.ts. Run [the project tests](docs/TESTING.md) from this checkout and test an installed consumer before publishing.

The app owns its trusted origin, message injection, account storage and routing. JavaScript checks cannot establish native trust.

Use synthetic fixtures and preserve MIT and third-party notices. Keep the public API compatible. Update source, generated outputs, tests and the handoff together. Do not depend on a sibling checkout, a production account or a private endpoint.

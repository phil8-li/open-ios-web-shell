# Open iOS Web Shell handoff

The Swift package supports separate tab histories. The optional TypeScript entry validates a supplied iOS bridge, document epoch, tab IDs, menu actions, lifecycle and insets. The demo does not inject a bridge.

## Start here

Read [requirements](REQUIREMENTS.md) and [architecture](ARCHITECTURE.md). Exercise `readNavigationEvent(message, epoch, acceptsTab)` before changing the implementation.

A student writes a draft, switches to a guide, returns, and retries after the web process ends. No stale message may change the selected page.

## Next change

Reject invalid origins, unknown destinations, old document epochs, non-finite insets and missing capabilities. Test both redirects and final main-frame responses.

See [the roadmap](ROADMAP.md) and [verification steps](TESTING.md). Record the commit, operating system, exact command and any unverified case when handing work to the next maintainer. Pass only public, reproducible examples between projects.

## Related library

[Open Design System](https://github.com/phil8-li/open-design-system) — Optional theme tokens must not become a requirement for a web host.

### Swift integration

WebOrigin validates canonical HTTPS origins and compares scheme, host and effective port. Supply trusted configuration only. Enable HTTP loopback solely for debug builds. Apply route restrictions separately.

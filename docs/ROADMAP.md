# Roadmap

What is open, in this order. What exists is in the [changelog](../CHANGELOG.md).

## Next

1. **Results from an iPhone** for the [list in the test guide](TESTING.md#physical-iphone-verification-protocol-hardware-only). Everything about touch, the keyboard, VoiceOver and memory pressure waits for this.
2. **A green simulator job**, then make it required. 8 of 10 tests pass. Swipe back is open: WebKit begins the gesture and then cancels it. After a failure the test changes one thing at a time, to show whether the script, UIKit or the shell is the cause. The accessibility audit has to run again after its corrections.
3. **Scroll positions after a killed page.** WebKit reports them 200 to 400 ms late. The page would have to report them itself, and that must not disturb the restore of WebKit.
4. **A smaller page client.** 6,383 bytes with gzip against a target of 5,120, without removing behavior.
5. **Times on a quiet machine** for the [targets that are open](PERFORMANCE.md#times).

## When someone needs it

- One revision for each tab in an editor without `tab`.
- Recipes for the camera, files and notifications with `RequestProvider`. Each needs a phone, usage texts and a privacy manifest.

## Not planned

- Sending drafts, an outbox, or merging two drafts. A message belongs to your service, and a draft must not send itself.
- Work without a network, sign-in, account storage.
- A general way for a page to run code in the app, read cookies or open files.
- Streams from the app to a page. A page can open its own.
- Histories on the disk. They contain private addresses, and their format is not stable.

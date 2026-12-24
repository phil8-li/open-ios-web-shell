# Requirements

What the product must do for a person, and the proof for each point.

## The story

Somebody writes a long message, looks something up in another tab, answers a call, and comes back. The text is there. It was not sent, not doubled and not replaced by an older one. If something could not be kept, the page or the app says so.

## Must be true

| Requirement | Proof |
| --- | --- |
| A page of a foreign site never gets the bridge, also after a redirect or in a frame | `PolicyTests`, `WebOriginTests`, `LiveShellTests` |
| No message of an old page changes the page on screen | `DocumentTests`, `LiveShellTests` |
| The shell does not remove a page that may hold unsaved text, also behind Back or in a frame | `DocumentTests` on random events, `LiveShellTests` |
| If the system ends a page and text is lost, the app hears it before the page loads again | `LiveShellTests` |
| Text that the page saved comes back after Back, a release, a killed page and an app restart | `PageClientTests`, `DraftStorageTests` |
| Each request gets one answer | `RequestCenterTests` |
| An old page works in a new app, a new page in an old app, and both in a browser | `compatibility.mjs` |
| The packed archive works in an empty project | The job `typescript` of the workflow |
| Someone can turn each part off without a change of the page | [Migration](MIGRATION.md#turn-a-part-off) |

## Must be checked on a phone

Input methods, dictation, paste, the software keyboard, VoiceOver, Dynamic Type, Reduce Motion, split view, swipe back, real suspension and real memory pressure. No result exists yet. [The list](TESTING.md#physical-iphone-verification-protocol-hardware-only)

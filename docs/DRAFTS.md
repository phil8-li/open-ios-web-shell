# Drafts

A page can save the text that the user types in the app. The app keeps it in memory, and in a file if you want. So the text survives the end of the page, and with a file also the end of the app.

A stored draft never sends itself. The shell gives it back only when the page asks with `load`. Show it, and let the user decide.

## Start in 5 minutes

In the app:

```swift
let folder = URL.applicationSupportDirectory.appending(path: "drafts/\(accountID)")
options.bridgeProvider = MyBridge()
options.drafts = ShellDraftOptions(
  storage: FileDraftStorage(directory: folder),
  storageFailed: { failure in log(failure.operation.rawValue, failure.message) })
```

In the page:

```js
import { createShellClient } from "@phil8-li/open-ios-web-shell/client"

const draft = createShellClient().draft("chat-42", { coversPage: true, onStatus: showStatus })
const stored = await draft.load()
if (stored) editor.value = stored.text
editor.oninput = () => draft.update(editor.value)
form.onsubmit = async () => { await send(editor.value); await draft.clear() }
```

Always call `load` before the first `update`. Otherwise the first save can be a conflict with a draft that the user has not seen.

Without `storage`, drafts are in memory only. Without `options.drafts`, a page cannot save drafts, and `hello` reports `draftBytes: 0`.

## What the answer to a save means

| Answer | Where the text is | What to do |
| --- | --- | --- |
| `saved`, `stored: "disk"` | In a file. It survives the end of the app. | Nothing |
| `saved`, `stored: "memory"` | In the app's memory. It survives the end of the page. | Nothing, if the app has no storage |
| The same with `storageError` | In memory. The storage failed (`failed`) or was too slow (`timeout`). | Tell the user. The next save tries the storage again, except after a failed start. |
| `conflict` | Not stored. Another change came first, and `current` is that draft, or `null` if it was removed. | Let the user choose |
| `refused` | Not stored. `limit`, `size` and `max` say why. The old draft is still there. | Tell the user what to shorten or remove |

A draft is named by its tab and its `key`, for example `"chat-42"`. The empty key is the tab's own draft, the one that `saveDraft(_:for:)` writes. Two names are the same only if their bytes are the same, so `"é"` as one code point and `"e"` with an accent are two drafts.

## Revisions and conflicts

Each accepted change gives the draft a new revision number: 1 for the first save, then one more each time. A save names the revision that it replaces (`base`).

- The base is right: the text is stored.
- The base is wrong and the text is the same: `saved`. So a page may repeat a save whose answer was lost.
- The base is wrong and the text is different: `conflict`. Nothing changes.
- A remove takes a revision too. So a late save cannot bring a sent text back.
- The app's own `saveDraft` has no base and always wins. If it replaces a page save that waits for the disk, that page save gets `conflict`.

To solve a conflict, show both texts:

```js
function showStatus(status, detail) {
  if (status !== "conflict") return
  ask("This draft was changed somewhere else.", {
    "Keep mine": () => draft.overwrite(editor.value),
    "Use the other": async () => { editor.value = (await draft.load())?.text ?? "" },
  })
}
```

The app remembers the numbers of 1,000 removed drafts. With more, and after `removeAllDrafts()`, a new draft can start with a higher number than 0. `load` and `remove` return the right one.

## Limits

`DraftLimits` counts UTF-8 bytes of the text.

| Limit | Default | Range | Answer |
| --- | --- | --- | --- |
| `entryBytes`, one draft | 65,536 | 1 to 1,048,576 | `refused`, `entry-bytes` |
| `totalBytes`, all drafts | 1,048,576 | `entryBytes` to 16,777,216 | `refused`, `total-bytes` |
| `entries`, number of drafts | 100 | 5 to 1,000 | `refused`, `entries` |

No limit removes or cuts a draft. When the storage is full, the user or the app must decide what goes:

```swift
for draft in controller.storedDrafts.suffix(10) {   // newest first, so these are the oldest
  offerToRemove(draft)                               // then controller.clearDraft(for: draft.destinationID, key: draft.key)
}
```

`expiresAfter` removes drafts by age, when the app starts. It is off by default.

## Four sizes of one text

`TextMetrics("👨‍👩‍👧")` in Swift and `textMetrics("👨‍👩‍👧")` in the page give the same numbers.

| Field | "👨‍👩‍👧" | "草稿" | Use it for |
| --- | ---: | ---: | --- |
| `utf8Bytes` | 18 | 6 | The draft limits |
| `utf16Units` | 8 | 2 | `string.length` and selections in JavaScript |
| `codePoints` | 5 | 2 | Services that count Unicode code points |
| `graphemes` | 1 | 2 | What you show to the user |

A JavaScript string can hold half of a surrogate pair. UTF-8 cannot, so the app stores U+FFFD (`�`) in its place.

## One folder for each account

The storage does not know who is signed in. Give each account its own folder, and give that folder to nothing else. When the user signs out:

```swift
try await controller.removeAllDrafts()   // memory first, then the files
controller.teardown()
```

If it throws, the memory is empty but files can be left. Try again, or delete the folder after `teardown`. `removeAllDrafts()` also works after `teardown`.

`clearDraft(for:)` removes the draft from memory at once and from the folder soon after. If that fails, `storageFailed` reports `remove`, and the old text can be back at the next start.

## What survives

| Event | Text that the page saved | Text that it did not save |
| --- | --- | --- |
| Back, or another tab | Yes | As long as WebKit keeps the page |
| The web process ends, or the shell releases the tab | Yes | No |
| The app ends or is killed | If the answer was `disk` | No |
| A power cut | The newest save can be missing. The one before it is intact. | No |
| `removeAllDrafts()` | No | The page still shows it |
| The app is removed | No | No |
| The app goes back to version 0.1.0 | The files stay, but 0.1.0 does not read them. They are back after the next update. A draft that you clear in 0.1.0 comes back too. | No |

The files are not in a backup, and they are encrypted until the first unlock after a restart. Both are options of `FileDraftStorage`. For more protection, pass `.complete`; then a save while the device is locked fails and the page hears `memory` with `failed`.

## When the storage fails

`storageFailed` gets the operation, the tab, the key and a message. It never gets the text.

- **`load`, the storage threw or took more than 2 seconds.** The storage stays off until the shell is created again, so files that nobody read are not overwritten. Drafts work in memory. A `load` of the page for any other draft fails with `failed` or `timeout`, because "nothing is stored" would be a guess.
- **`load`, with a count.** Damaged files were renamed, files of a newer version were left alone, or drafts did not fit the limits. The other drafts work. A draft that did not fit stays in its file until the page saves the same draft again.
- **`save`.** The text is in memory. The next save tries again. A write that takes more than 10 seconds is reported here; if it ends later, it counts.
- **`remove`.** The old text can come back at the next start.

At most one write runs for each draft. While it runs, only the newest text waits.

## Your own storage

Any type with the four methods of `DraftPersistence` works, for example one that uses your database.

- `load` runs once, before the first draft answer.
- `save` returns only when the text survives the end of the app. If it throws, the old draft must still be there.
- Calls for different drafts can run at the same time. Calls for one draft never do.
- Your error can contain private text. Only its domain and code reach `storageFailed`.

## File format

One file for each draft. The name is `<hash>.draft`, where the hash is the SHA-256 of the tab, one zero byte and the key, in hexadecimal.

```text
{"bytes":106,"format":"webshell-draft","sha256":"…","version":1}
{"destinationID":"notes","key":"chat-42","revision":1,"savedAt":"2027-01-15T08:00:00.123Z","text":"hello"}
```

`bytes` and `sha256` describe everything after the first line feed. The header line has at most 1,024 bytes. The file is not encrypted by the package.

- A save writes `<hash>.….tmp`, orders it on the disk with `F_BARRIERFSYNC`, and renames it. A reader sees the old text or the new text.
- A file with a wrong size, checksum or name becomes `<hash>.….damaged`. The newest 16 stay for you to examine.
- A file with a higher `version` is counted and never read, changed or removed.
- Files with other names are ignored.

Two storages may use one folder in one process. The last save wins, and files are never mixed. Do not share a folder between two processes: a start in one can remove the temporary file of the other, and that save then fails.

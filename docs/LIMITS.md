# Limits and errors

Every limit, and for each failure what the app and the page should do. How the parts work is in [Requests](REQUESTS.md), [Drafts](DRAFTS.md) and [Web views](WEBVIEWS.md).

## Limits

| What | Limit | What happens at the limit |
| --- | --- | --- |
| Tabs | 1 to 5 | `ShellConfig` throws `.destinations` |
| One message of a page | 1,114,112 bytes, as many values, 32 levels of objects and lists | `too-large`, `invalid` |
| Open requests of one page | 16 | `busy` |
| App methods that ignore a cancellation and still run | 64 | New requests get `busy` |
| Request `id`, `method`, draft `key` | 1 to 64, 1 to 128, 0 to 256 UTF-16 units | `invalid` |
| Pages in WebKit's history that keep their session | 16 for one web view | An older page that returns from memory [connects again](WEBVIEWS.md#back-and-forward) |
| Epochs of `makeEpoch` that the shell remembers | The last 64 | A repeated one of these, or one of a page in the history, is replaced by a new UUID |
| Pages in the history that reported under the name of a later load | 64 for one web view | Names that the history no longer has go first |
| A page that reloads itself while the user opens another one | 3 times | Then the reload wins |
| A load that WebKit takes and does not begin | 1 to 2 s after the web process answers, at most about a minute, twice | The shell asks once more, then Retry appears |
| History of a released tab | 512 KiB | Only the address returns |
| Load of the stored drafts | 2 s | The storage stays off until the shell is made again. Drafts work in memory. |
| One write of a draft | 10 s | The page hears `memory` with `timeout` |
| Editors of the page client with unsaved text | 1,000 for one page | `client.draft` throws a `RangeError`. An editor with nothing left to save makes room. |
| Automatic recovery | 3 times in 60 s for one tab | Retry appears |
| A shared page that does not run its script | 10 s, then one `navigationAckTimeout` | The tab bar goes back to the tab that the page shows |

### Drafts

`DraftLimits` counts UTF-8 bytes. At a limit the page gets `refused` and the stored text stays.

| Limit | Default | Range | Name in the answer |
| --- | ---: | --- | --- |
| `entryBytes`, one draft | 65,536 | 1 to 1,048,576 | `entry-bytes` |
| `totalBytes`, all drafts | 1,048,576 | `entryBytes` to 16,777,216 | `total-bytes` |
| `entries`, number of drafts | 100 | 5 to 1,000 | `entries` |

The app remembers the revisions of 1,000 removed drafts. The storage keeps the newest 16 damaged files.

### Times of the page client

| What | Default | Option |
| --- | ---: | --- |
| Wait for the app, then work as a web page | 1,500 ms | `timeoutMs` |
| Wait for one answer | 30,000 ms | `requestTimeoutMs`, or `timeoutMs` of one request |
| Save after the last change | 250 ms | `delayMs` |
| Save at the latest after the first change | 1,000 ms | Fixed. At once when the page is hidden or left. |
| Second try after a failed save | 2,000 ms | Fixed |

## Error codes

Each `ShellRequestError` has one of these codes. The first 11 come from the app; the client also makes some of them itself. The last two exist only in the client. "Ran" says whether your method may have done its work: if so, repeat only what is safe to repeat.

| Code | Cause | Ran | What the app does | What the page does |
| --- | --- | --- | --- | --- |
| `stale-document` | The message is from a page that is not the current one | No | Nothing | Nothing. The new page asks for itself. |
| `not-connected` | A request came before `shell.hello` | No | Nothing | Wait for `client.ready`. The client does this. |
| `unsupported` | No such method, or drafts are off | No | Add the method to `methods`, or set `drafts` | Look in `client.info` before you show the button |
| `invalid` | A field is missing or wrong, or the data is too deep or no JSON, for example a `Date` or a `Map` | No, or your `decode` refused it | Correct the type that you decode | Correct the call. The message names the field. |
| `too-large` | The message or the answer is over the limit, or a stored draft is over the draft limits of the app | Yes, if the answer was too large | Return a reference in place of the data | Send less, or in parts |
| `busy` | Too many open requests, or your method said so | No | End your method when its task is cancelled | Wait for an answer, then ask again |
| `inactive` | The page or the app is not in front | No | Add the method to `backgroundMethods` if it needs no screen | Ask again when the user is back |
| `cancelled` | The page used its `AbortSignal` | Maybe | Stop the work in `withTaskCancellationHandler` | Nothing, or ask again |
| `timeout` | No answer in time | Maybe | Make the method faster. For drafts, read `storageFailed`. | Give a longer `timeoutMs`, or ask again |
| `failed` | Your method threw another error, its value is no JSON, or the storage failed | Maybe | Read your log. Throw a `ShellRequestError` to say more. | Say that it did not work, and offer to try again |
| `closed` | The shell ended, or the page called `dispose()` | Maybe | Make a new shell | Work as a web page |
| `no-shell` | A browser, an app without a bridge, or an app of 0.1.0 | No | Set `bridgeProvider`, and check the origin | Use the way of the web, for example a download |
| `left-page` | The user left the page before the answer came | Maybe | Nothing | Ask again if it still matters |

## Notices for one-way messages

A `rejected` message has one of these reasons. `onRejected` of the client gets it.

| Reason | Cause | What the page does |
| --- | --- | --- |
| `inactive`, `hidden` | The app or the tab is not in front | Send it again when the user is back, if it still matters |
| `duplicate` | An `action` without `seq` repeats the last one | Number your messages |
| `stale-sequence` | The `seq` is not higher than the last one | Count up, one counter for each page |
| `missing-capability` | The app did not offer it | Look in the capabilities first |
| `unknown-destination` | No tab has this id | Use an id of the app |
| `unsupported-version`, `invalid`, `too-large` | The message is wrong | Correct it |

## Failures that the app hears

**`storageFailed`** gets a `DraftStorageFailure`. The text is never in it.

| `operation` | What it means | What the app does |
| --- | --- | --- |
| `load`, with a count of drafts | Some files were damaged, of a newer version, or over the limits. The others work. | Log it. Raise the limits if drafts did not fit, or remove these with `clearDraft`. [What the page sees](DRAFTS.md#when-the-storage-fails) |
| `load`, other | Nothing was read. New drafts stay in memory, and the files stay as they are. | Tell the user. Make the shell again, for example after the first unlock. |
| `save` | The text is in memory only. The next save tries again. | Tell the user that a restart loses it |
| `remove` | The old text can be back at the next start | Remove it again |

**`didRefuseNavigation`** gets a `NavigationRefusal`. The page on screen stays.

| `reason` | What the app does |
| --- | --- |
| `untrustedOrigin`, `externalScheme` | If `isUserTap`, ask the user and open it in another app |
| `download` | If `isUserTap`, fetch the file yourself |
| `httpStatus`, `unsupportedType` | Say that the page is not available |
| `deniedByHost` | Nothing. Your `shouldAllowNavigation` refused it. |
| `newWindow` | If `isUserTap`, open it in another app, or set `allowSameOriginPopupsInPlace` |
| `unansweredTabChange` | Nothing. If it happens often, correct the page's `onNavigate`. |

**`didLosePage`** gets a `ShellRecoveryState` when the system ended the process of a page. Its `reason` is `processTerminated` or `unsavedWebContentLost`.

**`recoveryState(for:)`** gives the same type at any time. This is its `ShellMemoryReason`.

| `reason` | What the app does |
| --- | --- |
| `active` | Nothing |
| `processTerminated`, `loadFailed` | Nothing: Retry is on screen. Or set `recoversAutomatically`. |
| `cleanViewEvicted` | Nothing. The tab comes back when the user selects it. |
| `unsavedWebContentLost` | Tell the user that text of this tab is gone. If `hasInMemoryDraft`, the app has a draft of this tab, with or without a key: look in `storedDrafts`. |
| `draftCapacityRejected` | `saveDraft` was refused because of a [draft limit](#drafts). The text is still only in the page. Offer to shorten it or to remove another draft. |
| `draftCapacityEvicted` | Only `ShellCoordinator` alone gives it. The controller drops no draft. |
| `shellTornDown`, `unknownDestination` | Correct the caller |

**`saveDraftResult`** gives a `ShellDraftSaveFailure`: `oversize` (any draft limit), `emptyDestination`, `unknownDestination` or `tornDown`. `didFallbackToWeb` says that a page did not connect in time; it works as a web page and can still connect later.

## What no part of the package does

- It does not keep text that a page never saved. [What survives](DRAFTS.md#what-survives)
- It does not repeat a request, and it cannot undo one.
- It does not limit how many one-way messages a page sends. Limit haptics and sheets in your provider.
- It does not encrypt drafts. iOS protects the files as you choose with `protection`.

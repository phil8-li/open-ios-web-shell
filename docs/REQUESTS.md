# Requests

A page can ask the app for something and gets one answer: a value, or an error with a code. It works for the drafts of [DRAFTS.md](DRAFTS.md) and for methods of your own app.

## Your own method: a share sheet

```swift
struct Actions: RequestProvider {
  let methods = ["share"]
  struct Item: Decodable { let text: String }

  @MainActor func respond(to request: ShellRequest) async throws -> any Encodable & Sendable {
    let item = try request.decode(Item.self)          // wrong parameters give "invalid"
    let sheet = UIActivityViewController(activityItems: [item.text], applicationActivities: nil)
    return await withCheckedContinuation { reply in
      sheet.completionWithItemsHandler = { _, done, _, _ in reply.resume(returning: ["shared": done]) }
      topViewController().present(sheet, animated: true)
    }
  }
}
options.requestProvider = Actions()
```

```js
const { shared } = await client.request("share", { text: "Hello" })
```

On iPad, also give the sheet a source view.

The app decides, not the page. Check the parameters, look up an id in your own list, and never use a parameter as a script, a file path or a URL that you open without a check. If a method uses the camera, the microphone, photos or notifications, the app asks the user for permission and holds the usage text. The page only learns the result.

`methods` is read when the shell is created. The page sees the list as `info.methods`. Names that start with `shell.` or `draft.` belong to the shell and are left out.

A return value is written with `JSONEncoder`. A date becomes a number, as `JSONEncoder` does by default; return a text if the page needs one. `String?.none` becomes `null`.

## Cancellation

The task of `respond` is cancelled when the page cancels, when the user leaves the page, and when the shell ends. The page gets its answer at once and does not wait for your code. If your code goes on, its result is dropped.

- Use `withTaskCancellationHandler` to close a sheet or to stop a download.
- After 64 calls that ignore the cancellation and still run, new requests get `busy`.
- Cancelling does not undo what your method did.

The shell sends no request twice and does not repeat one after an error. But a page can ask again because it did not hear the answer, for example after `timeout`. So make each method that changes something safe to repeat: let the page send an id of its own, and answer the second call with the result of the first.

A draft request is not cancelled. A save that arrived gets its true answer, also when the user comes back to the page later.

## Hidden pages

A method runs only when its page is on screen and the app is active. Other calls get `inactive`. List a method in `backgroundMethods` if it may also run for a hidden tab or an inactive app. Drafts can always be saved.

## Error codes

| Code | Cause | Repair |
| --- | --- | --- |
| `stale-document` | The message is from a page that is not on screen any more | Nothing. The new page asks for itself. |
| `not-connected` | The page did not finish the handshake | Send `shell.hello` first. The client does this. |
| `unsupported` | The app has no such method, or no drafts | Read `info.methods` before you offer the action |
| `invalid` | A field is missing or has the wrong type, the id is in use, or the data has more than 32 levels | Read the message; correct the call |
| `too-large` | The message or the answer is over 1,114,112 bytes | Send a reference, or parts |
| `busy` | 16 requests of this page are open | Wait for an answer |
| `inactive` | The page or the app is not in front | Ask again when the user is back |
| `cancelled` | The page cancelled, or the user left the page | Ask again if it is still needed |
| `timeout` | The app's storage did not answer in time | Try again later |
| `failed` | Your method threw an error, its value is no JSON, or the storage failed | Look at the app's log |
| `closed` | The shell ended | Work as a web page |

To choose the code and the text yourself, throw `ShellRequestError(.busy, "The sheet is open. Close it first.")`. The message goes to the page, so leave private data out. The page gets only a fixed text for every other error.

The checks run in this order: shape and id, size, document, handshake, name, parameters, open requests, visibility.

## The wire

The page calls `__webShellBridge.request(message)`. The promise always resolves with one of these two:

```js
{ ok: true, value }
{ ok: false, error: { code, message } }
```

| Message | Value |
| --- | --- |
| `{ version: 2, epoch, type: "request", id, method, params? }` | See below |
| `{ version: 2, epoch, type: "cancel", id }` | `{ cancelled }`: `false` if that request already ended, or is a draft request |

| Method | `params` | `value` |
| --- | --- | --- |
| `shell.hello` | | `{ version, lifecycle, visible, methods, limits: { messageBytes, draftBytes, concurrentRequests } }` |
| `draft.load` | `{ key, tab? }` | `{ found, revision, text?, savedAt? }` |
| `draft.save` | `{ key, tab?, text, base, clean? }` | `{ status: "saved", revision, stored, storageError? }`, `{ status: "conflict", revision, current }` or `{ status: "refused", revision, limit, size, max }` |
| `draft.remove` | `{ key, tab?, clean? }` | `{ revision }` |

- `id` is a text of 1 to 64 UTF-16 units and is new for each open request. `method` has 1 to 128, `key` 0 to 256.
- `tab` is for a shared web view. A page in its own web view can only use its own tab.
- `clean: true` says that this draft is all the unsaved text of the page. The app may then release the page to free memory.
- `savedAt` is an ISO 8601 time in UTC, in whole seconds.
- The size of a message is the UTF-8 length of all its texts and field names, plus 8 for each number and Boolean.

[`fixtures/requests.json`](../fixtures/requests.json) has 22 messages with their answers. The Swift tests and the page client both run them.

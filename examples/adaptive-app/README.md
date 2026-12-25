# Adaptive app

A small notes app in native tabs that keeps what a person typed. The page is plain HTML, CSS and JavaScript. The app around it has 90 lines of Swift.

It shows how two packages work together through their public entries: Open iOS Web Shell gives the tabs, the drafts and one request, and Open Design System gives the colors, the type and the spacing. It is an example, not a dependency of either of them. All notes are invented, and nothing leaves your machine.

## Run it

You need Node.js 24 or newer.

```sh
npm ci
npm start
```

Open `http://127.0.0.1:5184/`. In a browser the page works, and says that no copy of your text is kept.

For the app you need macOS, Xcode 16 or newer and XcodeGen. Leave the server on, and in a second terminal run:

```sh
xcodegen generate && open AdaptiveApp.xcodeproj
```

| Command | What it does |
| --- | --- |
| `npm test` | The server, and each scenario and fault in a real `WKWebView`. Needs macOS and Swift 6; on another system only the server is tested, and it says so. |
| `npm run stress -- --rounds 100 --seed 1` | The same invariants, 100 times for each way to lose a page, and 1,000 navigations |
| `npm run stress -- --rounds 20 --seed 7 --only testBack` | One of them |

## How data flows

```text
 page                                        app (Swift)                      server
 ─────────────────────────────────────       ──────────────────────────       ────────────────
 field ──▶ note.js ── draft, 250 ms ───────▶ WebShell ──▶ FileDraftStorage
             │  ▲                                                               notes, each with a
             │  └── what the app has kept                                       version and the id
             └── Save ── id, version ──────▶ SaveNote ── POST, the same ──────▶ of its last save
 shell.js ◀── safe area, keyboard ────────── WebShell
```

Read `web/note.js` first. It decides between the three copies of a text.

| File | Content |
| --- | --- |
| `web/note.js` | One open note: draft, save, cancel, conflict |
| `web/notes.js`, `web/app.css` | The list, the note, the words that the person reads, the layout |
| `web/place.js` | The same part of a long text stays on screen after a rotation, unless the person scrolls or types |
| `web/shell.js` | The connection to the app, and the space for bars and keyboard |
| `web/appearance.js`, `web/settings.js` | Colors and text size, before the first paint |
| `Swift/Host/NotesHost.swift` | The app: two tabs, a folder for drafts, `note.save` |
| `Swift/Tests/` | The scenarios, and a stage that takes the place of UIKit on macOS |

## Who owns which state

| State | Owner | It ends |
| --- | --- | --- |
| Text on screen, focus, selection, place in the text | The page | With the page |
| Text that is not saved, the version it began with, and the id of a save without an answer | The app, in one file for each note | When the server confirmed the save |
| Saved notes, their versions, and the id of the last save of each | The server | |
| Colors and text size | Local storage | With the app's website data |
| Which page is in which tab, and Back | The shell | With the app |

**One tap, one save.** The page makes an id for each save and writes it into the draft before it sends anything. After a kill or a lost answer, the draft still has the id, and the next tap sends the same one. If the note still has that text, the server says "saved" and stores nothing. The id of a `ShellRequest` cannot do this, because it starts again on each page.

**No text goes away without a question.** The draft also names the version of the server that its text began with, and each save sends it. If another device saved a newer text in the meantime, the server says "changed", also to a save that it had stored before. The page then keeps your text and asks: save it in place of the other one, or use the other copy.

The first line of a draft holds both: `3 9f86d081884c7d659a2feaa0c55ad015`, then the text. A draft without an id has 32 dashes there, so a tap on Save never makes a draft too long. A draft without a version counts as an old one, and the page asks.

## The layout

- One column shows the list or the note. Both are side by side when the container has 48 em. An em grows with the text, so at 200% text two columns need 1,536 px.
- The open field is the same element in both layouts. So a rotation cannot lose its text, focus or selection.
- Text sizes come from the `--type-*` tokens times `--native-text-scale`. On an iPhone the page takes the scale from the text size of the person, from 80% to 200%.
- The shell says what covers the page, for example the keyboard. `shell.js` gives these sizes to the `--mobile-*` tokens.

## What must always hold

`npm test` and `npm run stress` print one line for each, with the number of checks.

1. After quick navigations, many of which cancel the one before, the tab bar, the shell, WebKit and the page agree. The bridge answers this page. A link from another app shows its page.
2. A draft of 50,000 characters with emoji and Chinese text survives a tab change, Back, the release of its tab, the end of the web process, the end of the app, and the loss of the connection.
3. One tap saves once, also after a kill between the request and the answer.
4. Another size, inset, keyboard or text size loses no text, focus, selection or place. Nothing is cut at 320 to 1,366 px and 100% to 200% text.
5. Offline, typing goes on, the page says that nothing was sent, and nothing is sent without a tap.

A failure also prints the seed, and for each step where the tab bar, the shell, WebKit and the page think that the person is. `npm run stress -- --seed <number> --only <test>` runs the same steps again. The times of WebKit are not the same each time.

`Swift/Tests/ComparisonTests.swift` does the same steps in WebKit alone, in the shell without its bridge, and in this app. So a failure says which of the three did it. What WebKit does alone is only printed.

Rotation, split view, keyboard and text size are simulated: the tests change the size of the web view, the insets that the shell reports, and the text size of the page.

## What each fault does

| Fault | What the person sees |
| --- | --- |
| The page, its process or the app ends | The text is back. The page sends nothing by itself. |
| The app ends after the server got the note | "Saved", without a second save. If another device replaced that text since then, the same question as below. |
| No connection | "No connection. Nothing was sent." The text stays. |
| A link that cannot load | Retry. The text is back when the note opens again. |
| No answer, or Cancel | "The server did not confirm the note. Save it again to be sure." |
| The note changed on the server | A question. "Save note" replaces the other text, "Use the other copy" replaces yours. |
| Another page of the app changed the draft | The newer text, or a choice between both when this page has text of its own |
| The draft is over 262,144 bytes | How much is too long. The text stays on the page, and the older copy stays in the app. If the page ends after such a save, the older copy comes back with the question above. |
| The save is over 1,114,112 bytes | "The note is too long. Nothing was sent." |
| A page comes without the scripts of the shell | The shell loads it again, once |
| A person leaves a page before its own scripts are there, and goes Back | WebKit shows the page, but it is dead. `appearance.js` loads it again within a second. |
| No app, for example a browser | "No copy is kept, so closing this page loses the text" |

## What a real app still has to do

- **Sign in.** The server here takes notes from everyone who can reach it. Give each account its own folder for drafts and its own website data, and delete both at sign-out.
- **Use your HTTPS origin.** `NotesApp.swift` allows the loopback address. A release must not.
- **Store the notes.** The server has them in memory. Store the version, the text and the id of the save together, in one step.
- **Show the other text** before a save replaces it.
- **Protect drafts.** They are plain files, encrypted by iOS until the first unlock.

## Limits

- Text of the last second can be lost when a process ends. The page saves 250 ms after a change.
- The place in a long note is not kept when its tab is released or its process ends.
- Tested with WebKit on macOS. **An iPhone and a simulator are not tested.** [The protocol for a phone](PHONE.md) has the steps.
- If you go on typing after a save without an answer, and the page ends then, the question about the server can be about your own earlier text.
- The tests do not use `WebShellController`, because it needs UIKit. They run the shell's runtime below it, with a stage in `Swift/Tests/Stage.swift`.

# Migration

From 0.1.0 to 0.2, and back. From 0.2.0 to 0.2.1 there is nothing to change. If your `makeEpoch` gives the same name again, the shell now takes a new UUID in its place. What works with what is in [Compatibility](COMPATIBILITY.md); each change is in the [Changelog](../CHANGELOG.md).

## Upgrade

The app and the web page can go first or second. Each pair of old and new works.

1. **Update the Swift package.** Your code compiles without a change. Then read [what is different](#what-is-different-without-any-new-option).
2. **Update the npm package.** The root entry has the same 25 exports and types.
3. **Turn drafts on,** if you want them. Set `options.drafts`, and use the [page client](CLIENT.md) for your editor. You need a `bridgeProvider`.
4. **Add methods** with a `requestProvider`, one at a time.
5. **Set a tab limit** with `maxActiveWebViews`, after your pages save their drafts with `coversPage`.

If your page connects with `createHandshakeController` today, [replace it with the client](CLIENT.md#moving-from-createhandshakecontroller) or keep it. Use one of the two in a page, not both.

Drafts that your own app stored before 0.2.0 stay yours. Copy one with `saveDraft(_:for:)` after the shell started, and delete your copy only after you see it in `storedDrafts` and, with a file storage, after a restart.

## What is different without any new option

These are corrections. Look here if a test of your app changes.

- A page that Back brings back keeps its bridge. In 0.1.0 its messages were refused.
- **`viewport` counts only what covers the web view.** `top`, `right`, `bottom` and `left` were the safe area of the whole screen. The web view lies inside it, so a page that used them as padding had the space twice: 44 points under the title bar. They are 0 now, and `width` and `height` are the size of the web view. If your page subtracted a bar itself, remove that. `keyboard` is unchanged.
- A tab with unsaved text on a page behind Back is not released. In 0.1.0 that text was lost.
- A `target="_blank"` link of your own site still does nothing by default, but `didRefuseNavigation` hears of it with `newWindow`.
- If you used `requests` or `drafts` as capability names of your own, choose other names. The page sees them only when the app has a `requestProvider` or `drafts`.
- A deep link to the open address does not reload a page with unsaved text. `ShellDeepLink.keepsPage` is then `true`.
- A shared page with unsaved text that does not answer a tab change stays. The tab bar goes back to its tab. In 0.1.0 it was replaced.
- Retry after a killed web process keeps the history and the scroll position. The answer to a form comes back with GET.
- `recoveryState(for:)` gives `unsavedWebContentLost` for each tab that lost text, also when an older draft exists.
- A version 2 `action` without `seq` that repeats the last `revision` and `id` is refused. Send `seq`.
- A message over 1,114,112 bytes is refused.
- A link with `download` is refused and reported. In 0.1.0 it replaced the page.
- Frames may load `srcdoc`, `about:blank` and `blob:` documents of a trusted origin.
- A page that connects after the timeout is connected. In 0.1.0 it stayed a web page for the app.
- Version 2 pages get `rejected` messages. The readers of 0.1.0 ignore them.

In the TypeScript model for tests:

- Loads can start while the app is inactive or in the background. Only a recovery cannot start in the background.
- The background ends only an unfinished recovery and an unfinished Back.
- A new page clears `focus` and `selection`.
- A process that ends during a load recovers to the address of that load.
- `getRecoveryState` gives `unsaved-webcontent-lost` also when an older draft exists, and for text on a page behind Back. Such text also keeps its tab in `evictCleanInactive`.

## Turn a part off

No page has to change. The next page that loads sees it.

| To turn off | Do this | What the page sees |
| --- | --- | --- |
| Drafts | Remove `options.drafts` | Status `unsaved`. The files stay. |
| Requests | Remove `options.requestProvider` | `unsupported` |
| A native effect | Remove its capability or its provider | The message gets `missing-capability` |
| Native control of the tab bar | Remove `chrome` from the capabilities | The page keeps its own tab bar |
| Version 2 | Return `[.v1]` from `supportedVersions` | A page with the root entry uses version 1. The page client needs version 2 here, so it works as a web page. |
| The bridge | Remove `bridgeProvider` | `mode` is `web` |
| One web view for all tabs | Set `sharedWebView` to `false` | Each tab has its own page |

## Go back to 0.1.0

1. Install the older app, the older page, or both. Do not delete the draft folder.
2. The files stay. 0.1.0 does not read, change or remove them, so the user does not see these drafts for now.
3. A draft that the user clears in 0.1.0 is cleared there only. Its file comes back after the next upgrade.
4. After the next upgrade, the drafts are back, unless `expiresAfter` removes them.

A page that imports `./client` cannot go back to a 0.1.0 package, because that entry does not exist there. The page can stay on 0.2.0 while the app goes back: it says `unsaved`.

**Never delete drafts as a step of an upgrade or a rollback.**

If a later version changes the file format, it gives the files a higher `version`. 0.2.0 counts such files and leaves them alone.

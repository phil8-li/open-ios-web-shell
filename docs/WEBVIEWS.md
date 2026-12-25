# Web views: which page is on screen, and when it may go

The shell does not release or reload the current page of a tab while that page may hold unsaved text. It follows each document through links, Back, a killed web process and a memory warning. This page says what it knows, what it does, and what you can choose.

## Choose a tab limit

```swift
options.maxActiveWebViews = 2   // nil keeps every tab that the user opened
options.recoversAutomatically = true
```

`maxActiveWebViews` is a soft limit for hidden tabs. A tab over the limit is released when it holds no unsaved text. It comes back with its address, scroll position and history. A memory warning does the same with a limit of 1.

| | Keep all (`nil`) | `2` | `1` |
| --- | --- | --- | --- |
| Memory | One web process for each opened tab | At most two, plus tabs with unsaved text | One, plus tabs with unsaved text |
| Return to a hidden tab | At once | At once for one tab, a load for the others | A load each time |
| Good for | Small pages, few tabs | Most apps | Heavy pages, old devices |

A trial with five heavy pages (4,000 rows and a large script heap each), without text:

| `maxActiveWebViews` | Web process memory | Return to a random other tab, median / p95 | Scroll position lost |
| --- | ---: | ---: | ---: |
| `nil` | 346 MB in 5 processes | 4 / 19 ms | 0 of 40 |
| `2` | 143 MB in 2 processes | 195 / 300 ms | 0 of 40 |
| `1` | 75 MB in 1 process | 195 / 273 ms | 0 of 40 |

This was macOS WebKit on a busy development machine, one run of commit `a8d1f22`, not an iPhone. The memory is a good guide; the times were slowed by other work. [Machine and method](PERFORMANCE.md#how-it-was-measured) With a limit of 2, three of four random returns are loads, so the median is a load too. A user who goes back and forth between two tabs never waits.

WebKit ends the process of a released tab in its own time. That took from under a second to over 40 seconds here, so do not expect the memory at once.

`sharedWebView: true` uses one web view for all tabs. It is fast and small, but the page must answer the `navigate` message and draw every tab itself. It should also put the tab into its address, for example with `history.replaceState`: after a reload it shows what that address names, and the shell does not send the last `navigate` again.

## When a hidden tab may be released

| The page | Released? |
| --- | --- |
| The user typed nothing | Yes |
| The user typed, and no draft has the text | No. Text in a frame of the page counts too. |
| The user typed on a page behind Back, and no draft has the text | No, unless the page sent it with a form (POST) |
| The page saved a draft, but can hold more text | No |
| The page saved a draft with `clean: true` (in the client: `coversPage: true`) | Yes. One more edit ends this. |
| The app saved a draft with `saveDraft(_:for:)` and the page did not | No. The page cannot load that draft by itself. |
| It is loading, or came with Back and did not say yet which document it is | No |

Set `coversPage` only if the user can type nowhere else on that page. The shell sees `input`, `change` and `compositionstart` events, and the keyboard. It sees them in frames too, because rich text editors often use one. It cannot see text that a script changes without an event, or a drawing on a canvas. Save that text as a draft yourself.

WebKit keeps only a few pages of its history in memory, and it does not say when it drops one. So a tab can stay in memory for text that is gone already, until the user returns to that page, the history loses it, or 16 newer pages are there. Save drafts with `coversPage` to avoid this.

What returns after a release: the address, the scroll position, the pages behind Back, and each draft that the page loads again. What does not return: script variables, open menus, and form fields without a draft. If the history of a tab is over 512 KiB, or WebKit does not accept it, only the address returns. The history stays in memory. It is not written to disk, because it contains addresses and has no stable format.

## Back and Forward

WebKit can keep a page in memory and show it again without a load. The shell then gives that page its old session: the same epoch, version, sequence numbers and text state. The page needs no new code. It gets `lifecycle`, `viewport` and `chrome` again, because they can have changed.

The shell remembers 16 such pages for each web view. It counts only pages that WebKit's history still has, so a page that calls `location.replace` for each filter does not use them up. If an older page comes back from memory, it keeps its text and its epoch, but it has to connect again. The page client does that. A page with only the 0.1.0 library does not, so it works as a web page then, and the app hears `didFallbackToWeb`.

## Links that the shell does not open

`NavigationProvider.didRefuseNavigation` hears of each main-frame load that was refused. The page on screen stays.

```swift
func didRefuseNavigation(_ refusal: NavigationRefusal) {
  guard refusal.isUserTap, let url = refusal.url else { return }
  switch refusal.reason {
  case .untrustedOrigin, .externalScheme, .download, .newWindow: askBeforeOpening(url)
  case .httpStatus, .unsupportedType: showMessage("This page is not available.")
  case .deniedByHost, .unansweredTabChange: break
  }
}
```

- `isUserTap` is `true` only for a followed link. A redirect, a script and an HTTP error give `false`. Do not open another app without a tap. A script that clicks a link looks like a tap, so ask first.
- The address comes from the page. Check it before you open it, and do not log it: `mailto:` and `tel:` addresses are private data.
- An HTTPS link to another site that asks for a new window goes to `didRequestExternalURL`, as before, and not to `didRefuseNavigation`.
- A link of your own site that asks for a new window has the reason `newWindow`. Set `allowSameOriginPopupsInPlace` if such links should open in the tab.
- A page that is not on screen cannot ask for a window. The shell counts the attempt in `refusedNavigations` and does not call the app.

Frames inside a page may also load `srcdoc`, `about:blank` and `blob:` documents of a trusted origin, so a page can show generated HTML in a sandboxed frame. Such a frame cannot use the bridge. `shouldAllowNavigation` can refuse it.

## When a link cannot load

The tab shows Retry. The page that the user left is still in the web view behind it, with everything that was typed. Until another page is there, or the system ends the process, the shell goes on to take its drafts. So text that was typed a moment before the link is saved too. Nothing else of that page has an effect: its actions are refused, and app methods answer `inactive`, except those in `backgroundMethods`. The same holds for a page whose own load breaks off in the middle, if the user typed in it.

A deep link to the hidden page shows it again. Retry goes to the link that failed.

WebKit can also take a request and begin nothing, without a report. The shell first asks the web process two short questions with a script. The second one follows half a second after the first answer. A new process can need seconds on a busy device, and it can answer once before it begins the load. If both answers came and nothing began, or if no answer came in a minute, the shell opens the address again, and shows Retry if that begins nothing either. A load by address starts at the top of the page. After Back and a link in the same moment, the link wins, also when a busy web process hears of Back seconds later. A link, or a tab change that loads a page, also wins against a page that calls `location.reload()` in that moment. After three such reloads the page wins, so that this comes to an end.

## A page without the shell's scripts

The shell gives each page its bridge with scripts that WebKit runs before the page's own. While a load can still commit, the shell keeps the scripts that are there and adds the new ones on top, so a page that commits at any moment gets a bridge.

When the load of an HTML page has ended and the shell's script did not report under the name of this page, the shell looks once into the page. If the bridge is missing, or is the one of another load, it loads the address again, one time. It counts such pages in `missingScripts` and these loads in `scriptRepairs`. If the shell knows of unsaved text in the page, or the second load has no scripts either, the page stays and works as in a browser. The app then hears `didFallbackToWeb` after the handshake timeout. The shell cannot know of text that was typed into a page without scripts before it finished.

## A page that does not answer

In a shared web view the page must answer a tab change. If it does not answer in `navigationAckTimeout`:

1. Without unsaved text, the shell loads the address of the tab.
2. With unsaved text, the shell asks the page to run a small script. A page that was only busy gets one more timeout to answer. After 10 seconds without a sign of life, the shell stops waiting.
3. If there is still no answer, the page and its text stay. The native tab bar goes back to the tab that the page shows, and the host gets `unansweredTabChange`.

A deep link to exactly the open address does not reload a page with text either. The tab comes to the front. This also holds while another page loads, which then stops, and when the page is behind Retry after a failed link. A deep link that changes only the fragment jumps within the page.

## After the system ends a web process

Retry loads the last address and keeps the history and the scroll position. WebKit records a scroll position with a delay: on macOS, a position 400 ms old returned 25 of 25 times, and one 200 ms old never did. If the last page was the answer to a form, the shell loads its address with GET, in place of the history entry that would send the form again. An older answer to a form, some pages back, is still up to WebKit: if the user goes back to it and it is no longer in memory, WebKit sends the form again. A server that answers a form with a redirect avoids this.

A second Retry while the first one still loads does nothing. If the return of a released tab is interrupted, its history stays for the next try.

This is the scroll position of the page. A text field that scrolls has one of its own, and it starts at the top. [How the example keeps the place in a long text](../examples/adaptive-app/web/place.js) after a rotation, and why it never moves the text of a person who scrolls or types.

With `recoversAutomatically`, the visible tab loads again without a tap, at most 3 times in 60 seconds. Then Retry appears. In the background it waits until the app is active, and then does nothing if the user or a deep link has loaded the tab already.

`NavigationProvider.didLosePage` tells the app at once, before Retry appears or the page loads again:

```swift
func didLosePage(_ state: ShellRecoveryState) {
  guard state.reason == .unsavedWebContentLost else { return }
  showMessage("Text that was not saved is gone.")   // state.hasInMemoryDraft: an older draft exists
}
```

The shell calls it for the tab in the web view, and also for each other tab whose text ended with it: a shared page can hold text for several tabs. `recoveryState(for:)` says the same until the tab has a page again, so with `recoversAutomatically` it is too late to ask there. The text of pages behind Back counts too. Drafts are the only text that survives; see [Drafts](DRAFTS.md).

## Messages that the app did not act on

A version 2 page gets a `rejected` message with the reason, for example when it sends an action while the app is not active:

```json
{ "type": "rejected", "version": 2, "epoch": "…", "of": "action", "reason": "inactive", "ref": 7 }
```

`ref` is the `seq` of the refused message. [The reasons, and what to do](LIMITS.md#notices-for-one-way-messages). A page for 0.1.0 reads nothing. An `action` without `seq` that repeats the `revision` and `id` of the last one is a `duplicate`, so number your messages.

## Website data, texts and icons

```swift
options.websiteDataStore = { WKWebsiteDataStore(forIdentifier: accountID) }   // iOS 17
options.texts.retry = String(localized: "Page unavailable. Retry")
Destination(id: "home", title: "Home", path: "/", symbolName: "house")
```

By default cookies and local storage stay in memory and end with the shell. If you give a store, you also own its deletion at sign-out.

## Metrics

`controller.metrics` counts since the start of the shell, without addresses or text: `resumedDocuments`, `releasedTabs`, `restoredTabs`, `refusedNavigations`, `rejectionNotices`, `missingScripts`, `scriptRepairs`, and the load counters of 0.1.0. If `restoredTabs` stays far behind `releasedTabs` while users return to their tabs, WebKit does not accept the saved histories.

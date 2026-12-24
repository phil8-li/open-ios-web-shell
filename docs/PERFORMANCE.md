# Performance

All values come from one development machine with WebKit on macOS. None comes from an iPhone or a simulator. Trust the counts and the sizes. The times are high, because other work ran at the same time.

## How it was measured

| | |
| --- | --- |
| Before | `300d5ea13766645a655ffb211b40537a033a0152`, version 0.1.0 |
| After | `a8d1f220c3e38207010468ff3c1fd1dbb6b69721`, version 0.2.0 |
| Machine | Apple M5 Pro, 15 cores, 48 GB, macOS 27.2.1 |
| Runtimes | WebKit 22625.2.8, Swift 6.4.2 with `-O`, Node 24.24.0 |
| Load average | 20 to 131 for "before", 22 to 215 for "after" |
| Method | A small stand-in for UIKit, a real `WKWebView` in a window off the screen, and a server on the same machine |

`n` is the number of measured rounds. With one run there is no p95. The harness for the web view is not in this repository. [What you can run](#measure-it-yourself)

## Text and connection

These are counts, so the load of the machine does not matter.

| What | Input | Before | After |
| --- | --- | ---: | ---: |
| Pages whose bridge was dead after Back | 100 returns | 100 | 0 |
| Drafts that the page got back after its process was killed | 100 kills, 50 of them during a load | 0 | 100 |
| Drafts lost after the answer `disk`, when the app was killed | 100 kills at random times, 2,872 confirmed saves | Not possible | 0 |
| Tabs with text that were released and came back with it | 100 returns | 0, never released | 100 |
| Actions of a page in an inactive app without any answer | 100 actions | 100 | 0 |
| Requests with two answers, and without one | 10,588 random messages | Not possible | 0 and 0 |
| Tab changes that ended on a wrong tab | 10,000 changes | 0 | 0 |
| Loads that ended on a wrong page, or with a dead bridge | 1,000 loads, most of them replaced or cancelled | 0 and 0 | 0 and 0 |
| Objects left after `teardown()` | 100 shells | 0 | 0 |
| **Scroll positions kept, page killed 50 ms after the scroll** | 100 kills | 0 | **0** |

WebKit tells the app about a scroll position with a delay. In 25 kills each, the position came back 0 times after 200 ms, 23 times after 300 ms, and 25 times from 400 ms on.

A run of ten real minutes made 3,236 random steps: tab changes, links, Back, saves, requests, kills and trips to the background. No state was wrong, no text was lost, and 541 of 541 requests got their answer. The footprint of the app process grew by 0.85 MB a minute. A separate run showed no growth of the live heap that explains it: 0.2 KB for one more round, and 1.4 KB for one more shell (0.1.0: 1.0 KB).

## Memory

Five tabs with a heavy page each (4,000 rows and 200,000 objects) and typed text, then a memory warning, which keeps one web view. The value is the memory of the web processes, one run each.

| Time after the warning | Before | After |
| --- | ---: | ---: |
| Before it | 510 MB in 5 processes | 568 MB in 5 |
| 15 s | 508 MB in 5 | 568 MB in 5 |
| 45 s | 508 MB in 5 | 116 MB in 1 |

The target was at least 50% less after 15 seconds. It is **not met** in this run: 0.2.0 releases the tabs at once, but WebKit ended their processes later, here between 15 and 45 seconds. In a later run of the same code they ended within 15 seconds: 109 MB in 1 process, 80% less. 0.1.0 never releases a tab with text. [Memory and return time for each tab limit](WEBVIEWS.md#choose-a-tab-limit)

## Times

Median / p95. "No target" means that no limit was set before the work began.

| What | n | Before | After | Target for p95 | Met |
| --- | ---: | ---: | ---: | ---: | --- |
| Request and answer, 20 characters | 500 | | 1 / 4 ms | 10 ms | Yes |
| Request and answer, 100,000 characters | 50 | | 4 / 7 ms | No target | |
| 16 requests at the same time | 50 | | 5 / 13 ms | No target | |
| Save of 64 KB, from the page to `memory` | 100 | | 3 / 7 ms | No target | |
| Save of 64 KB, from the page to `disk` | 100 | | 13 / 33 ms | 20 ms | **No** |
| Write of one 64 KB file | 100 | | 7.3 / 25.3 ms | 10 ms | **No** |
| The same without the package, as a control | 100 | | 4.9 / 15.9 ms | | |
| Load of 100 drafts of 10 KB | 50 | | 53 / 163 ms | 50 ms | **No** |
| The same without the package, as a control | 50 | | 28 / 126 ms | | |
| Return to a released heavy tab | 100 | | 446 / 691 ms | 500 ms | **No** |
| Change to a tab that is in memory | 1,000 | 1.7 / 8.2 ms | 3.4 / 18.0 ms | 100 ms | Yes |
| The same, changes 9,001 to 10,000 of one session | 1,000 | 2.0 / 4.0 ms | 6.1 / 34.8 ms, one took 8.1 s | 100 ms | Yes |
| One message of 1 KB to the app | 30 | 1.8 / 16.7 ms | 7.5 / 23.0 ms | 10 ms | **No** |
| 1,000 messages in a row | 30 | 278 / 465 ms | 212 / 337 ms | No target | |
| Coordinator: one tab change | 100 | 1.10 / 1.39 us | 1.07 / 1.22 us | No target | |
| Coordinator: one message | 100 | 1.42 / 1.71 us | 1.00 / 1.18 us | No target | |

**What these times cannot show.** The two runs of the tab changes and of the message had a different load, 27 to 83 before and 83 to 103 after. So they do not say whether 0.2.0 is slower there, and the message of 1 KB misses its target in both. On a quieter machine 0.1.0 took 0.3 / 1.9 ms for a tab change and 1.3 / 1.6 ms for the message. A later run of both versions in turn compared the processor time of the app for 3,000 tab changes: 0.2.0 used 6% more, but the four rounds went from 25% less to 25% more, so this proves nothing either. The control rows miss the file targets too, so the file targets are open until a run on a quiet machine. The load of 100 drafts can miss its target there also, because the package added about 25 ms to the median here.

## Size

With gzip at level 9. The default level of Node gives 40 to 110 bytes more, and the test uses that one.

| File | 0.1.0 | 0.2.0 |
| --- | ---: | ---: |
| `dist/index.js`, gzip | 17,371 bytes | 17,430 bytes |
| `dist/client.js`, gzip, without `index.js` | | 6,383 bytes |
| `dist/client.js`, minified with esbuild, gzip | | 4,968 bytes |

The target for `client.js` was 5,120 bytes as shipped, and it is **not met**. The file is not minified, so that you can read it. The client imports `index.js`, so a page without a bundler loads both. `client.test.mjs` fails when one of the files grows by more than 3%.

## Not measured

Dropped frames at 60 and 120 Hz, a real suspension, real memory pressure and energy use. They need an iPhone.

## Measure it yourself

```sh
npm run build
npm run test:performance                                 # URL rules, messages and the model, next to an older commit
node bench.mjs --baseline 300d5ea                        # the same, next to 0.1.0
npm run test:stress                                      # tab changes, recoveries and memory of the model
npm run test:soak                                        # ten minutes in real time
```

These run in Node.js and test the TypeScript part only. The baseline comes from the Git history, so they need a full clone. For the app, use Instruments on an iPhone: [what to measure there](TESTING.md#physical-iphone-verification-protocol-hardware-only).

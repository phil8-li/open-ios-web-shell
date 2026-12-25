# What only a simulator or an iPhone can show

The tests run the page, the bridge, the drafts and WebKit on macOS. They do not run UIKit, a software keyboard, real memory pressure or VoiceOver. Write down the device, the iOS version, the commit and one result for each step: passed, failed, or not observed. Never write "passed" for something that you did not see.

**Before you start.** On a simulator, `npm start` on the same Mac is enough. On an iPhone, `127.0.0.1` is the phone: serve the pages from your own HTTPS origin, set it in `NotesApp.swift`, and set `isLoopbackAllowed` to `false`.

| | Do this | Expect this | Needs |
| --- | --- | --- | --- |
| 1 | Open Ridge trail. Look at the space above "All notes" and below Save. | No empty band under the navigation bar or over the tab bar | Simulator |
| 2 | Tap into the text. | The keyboard does not cover Save or the line that you type in. The page does not jump twice. | iPhone |
| 3 | Type 20 lines, put the cursor in the middle, and turn the phone. | Same text, focus, cursor and place. The keyboard stays. | iPhone |
| 4 | With a Pinyin or Kana keyboard, start a word, do not confirm it, and turn the phone. | The word is still marked, and can be confirmed once | iPhone |
| 5 | On an iPad, move the app into Split View and drag the divider from narrow to wide. | One column, then two. The text and the cursor stay. | Simulator |
| 6 | In Settings of iOS, choose the largest text size under Accessibility. Go back to the app without a restart. | The page has large text, at most 200%. No word is cut. Save can be reached. | Simulator |
| 7 | Type, wait for "A copy is kept on this device", and swipe the app away. Start it again. | The text is there. The server has no new save. | Simulator |
| 8 | Type, go Home at once, and wait a minute. Swipe the app away from there and start it again. | The text is there | iPhone |
| 9 | Type in a note, change to Settings, and open large apps until iOS ends the page. Come back. | The text is there after a short load. If the page was still alive, write "not observed". | iPhone |
| 10 | Switch on airplane mode. Type and tap Save. Switch it off and wait. | "No connection. Nothing was sent." Nothing is sent until you tap Save. | iPhone |
| 11 | Start a swipe back from the left edge, and let go before the middle. | The same page, text, focus and place | iPhone |
| 12 | Turn on VoiceOver. Go through the list, a note and Save. Save without a connection. | Each control has a name. The message about the connection is read once. | iPhone |
| 13 | Change the text size in the Settings tab of the app. Stop the app and start it again. | The size stays | Simulator |

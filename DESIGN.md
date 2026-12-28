---
tokens:
  --light: "#c9d3dc"
  --light-2: "#c9d3dc"
  --light-at: "50% 60%"
  --light-2-at: "50% 60%"
  --paper: "#ffffff"
  --paper-raised: "#f5f5f5"
  --ink: "#0e1a20"
  --ink-2: "rgba(14, 26, 32, 0.72)"
  --ink-3: "rgba(14, 26, 32, 0.62)"
  --rule: "rgba(12, 16, 20, 0.08)"
  --rule-strong: "rgba(14, 26, 32, 0.14)"
  --stage: "#050505"
  --stage-section: "#080808"
  --stage-raised: "#121212"
  --on-stage: "#fafafa"
  --on-stage-2: "rgba(255, 255, 255, 0.82)"
  --on-stage-3: "rgba(255, 255, 255, 0.6)"
  --stage-rule: "rgba(255, 255, 255, 0.1)"
  --stage-rule-strong: "rgba(255, 255, 255, 0.2)"
  --device: "#0b0c0e"
  --device-edge: "#1d2125"
  --reflection: "#f3f8fc"
  --screen: "#e4eaef"
  --screen-field: "#f1f5f8"
  --tab-bar: "#ffffff"
  --tab-on: "#d5dfe7"
  --tab-off: "#52606a"
  --bar-off: "#111316"
  --tab-dim: "rgba(255, 255, 255, 0.46)"
  --focus: "#1d4ed8"
  --focus-on-stage: "#fafafa"
  --font-sans: "\"Instrument Sans\", ui-sans-serif, system-ui, sans-serif"
  --font-mono: "\"Fragment Mono\", ui-monospace, monospace"
  --text-poster: "clamp(2.75rem, 5.5vw, 4.5rem)"
  --text-section: "clamp(2rem, 4.5vw, 3.75rem)"
  --text-value: "clamp(1.0625rem, 1.5vw, 1.375rem)"
  --text-lead: "1.125rem"
  --text-body: "1rem"
  --text-meta: "0.875rem"
  --wrap: "1184px"
  --gutter: "clamp(20px, 5vw, 64px)"
  --section: "clamp(72px, 10vw, 152px)"
  --nav-h: "56px"
  --radius-control: "10px"
  --radius-code: "12px"
  --radius-frame: "clamp(16px, 3vw, 32px)"
  --radius-frame-super: "clamp(40px, 9vw, 128px)"
  --ease-out: "cubic-bezier(0.16, 1, 0.3, 1)"
  --ease-in-out: "cubic-bezier(0.65, 0, 0.35, 1)"
  --grain-paper: "url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='200' height='200'%3E%3Cfilter id='n' x='0' y='0' width='100%25' height='100%25'%3E%3CfeTurbulence type='fractalNoise' baseFrequency='.7' numOctaves='2' seed='7' stitchTiles='stitch'/%3E%3CfeColorMatrix values='0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 .12 0 0 0 -.0495'/%3E%3C/filter%3E%3Crect width='200' height='200' filter='url%28%23n%29'/%3E%3C/svg%3E\")"
  --grain-stage: "url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='200' height='200'%3E%3Cfilter id='n' x='0' y='0' width='100%25' height='100%25'%3E%3CfeTurbulence type='fractalNoise' baseFrequency='.7' numOctaves='2' seed='7' stitchTiles='stitch'/%3E%3CfeColorMatrix values='0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 .17 0 0 0 -.0765'/%3E%3C/filter%3E%3Crect width='200' height='200' filter='url%28%23n%29'/%3E%3C/svg%3E\")"
---
# Open iOS Web Shell

The page is one short film. It opens close on a black phone, explains itself on white paper, and ends closer still on the tab bar. The phone shows a working field journal, because the product is about a page that can end and a tab bar that does not.

## The parts

| Part | What it shows | Why |
| --- | --- | --- |
| Hero | The lower part of a plain black phone. Its top runs into the dark and one white reflection follows the rim. The tab bar is the brightest part. | The tab bar is what the package adds, so the light is there. |
| Paper | Four sections: the demo, how to use it, what it does and where it stops, open source. | The reader checks one claim, then copies one example. |
| Last frame | The tab bar alone, wider than the window. The screen above it is off. One tab is lit: the last one the reader chose. | The app kept the reader's place. |

## Rules

| Rule | Why | Scope | Escape |
| --- | --- | --- | --- |
| Do use Instrument Sans for text and Fragment Mono for code. Titles on black are condensed and bold. | One family across the sibling projects. | Site and comparison | None. |
| Do keep the paper free of color. Links, buttons and labels are ink. | The two dark frames carry the mood, so the text can stay quiet. | Every section between the hero and the footer | The lake picture is content and keeps its own colors. |
| Do keep black to the hero, the footer and the demo frame. | A dark block then always means a screen. | Landing page | The comparison has a short black footer. |
| Do keep the tab bar still while the page changes or ends. | It is the promise of the product. | Hero and demo | None. |
| Do run the shipped client for each result, and say that the app side is simulated. | No UIKit or WKWebView runs in a browser. | Every case | If a script fails, show the still picture and say so. |
| Don't send example addresses or journal text to the network. | A visitor can type private text. | Hero and demo | None. |
| Don't draw a phone around the hero on a small screen. | The reader already holds one. | 700px and below | None. |
| Don't add shaders, blur, glow or loops. | The object moves once, when it settles. After that it only answers the reader. | Whole site | None. |

Colors, type, space and motion are tokens in the first `:root` block of `site/styles.css`. The list above this text repeats them, and `site/check.mjs` compares the two and checks the contrast. Follow [the contribution guide](CONTRIBUTING.md) for the build and audit commands.

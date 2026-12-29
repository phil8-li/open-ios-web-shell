---
tokens:
  --light: "#cfe2ea"
  --paper: "#ffffff"
  --paper-soft: "#f5f5f5"
  --ink: "#0e1a20"
  --ink-2: "rgba(14, 26, 32, 0.72)"
  --ink-3: "rgba(14, 26, 32, 0.66)"
  --rule: "rgba(14, 26, 32, 0.08)"
  --rule-strong: "rgba(14, 26, 32, 0.14)"
  --stage: "#080808"
  --stage-raised: "#161616"
  --on-stage: "#fafafa"
  --on-stage-2: "rgba(255, 255, 255, 0.76)"
  --on-stage-3: "rgba(255, 255, 255, 0.6)"
  --stage-rule: "rgba(255, 255, 255, 0.1)"
  --stage-rule-strong: "rgba(255, 255, 255, 0.24)"
  --water-deep: "#0b1922"
  --twilight: "#10202b"
  --shore-scrim: "rgba(8, 12, 16, 0.7)"
  --reflection: "#f3f8fc"
  --screen: "#e4eaef"
  --screen-field: "#f1f5f8"
  --tab-bar: "#ffffff"
  --tab-on: "#d5dfe7"
  --tab-off: "#52606a"
  --bar-off: "#111316"
  --tab-dim: "rgba(255, 255, 255, 0.5)"
  --focus: "#1d4ed8"
  --focus-on-stage: "#fafafa"
  --font-sans: "\"Instrument Sans\", ui-sans-serif, system-ui, sans-serif"
  --font-mono: "\"Fragment Mono\", ui-monospace, monospace"
  --text-hero: "clamp(2.5rem, 5.6vw, 5.25rem)"
  --text-close: "clamp(2.75rem, 8vw, 8rem)"
  --text-section: "clamp(2rem, 4.5vw, 3.75rem)"
  --text-value: "clamp(1.75rem, 3.2vw, 2.75rem)"
  --text-lead: "1.125rem"
  --text-body: "1rem"
  --text-meta: "0.875rem"
  --w-thought: "800px"
  --w-rows: "980px"
  --w-proof: "1040px"
  --w-wide: "1200px"
  --gutter: "clamp(20px, 5vw, 64px)"
  --chapter: "clamp(80px, 10vw, 144px)"
  --thought-gap: "clamp(32px, 4vw, 56px)"
  --nav-h: "max(56px, 3.5rem)"
  --radius-control: "10px"
  --radius-code: "12px"
  --radius-stage: "clamp(14px, 1.8vw, 24px)"
  --ease-out: "cubic-bezier(0.16, 1, 0.3, 1)"
  --ease-in-out: "cubic-bezier(0.65, 0, 0.35, 1)"
  --grain-paper: "url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='200' height='200'%3E%3Cfilter id='n' x='0' y='0' width='100%25' height='100%25'%3E%3CfeTurbulence type='fractalNoise' baseFrequency='.7' numOctaves='2' seed='7' stitchTiles='stitch'/%3E%3CfeColorMatrix values='0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 .12 0 0 0 -.0495'/%3E%3C/filter%3E%3Crect width='200' height='200' filter='url%28%23n%29'/%3E%3C/svg%3E\")"
  --grain-stage: "url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='200' height='200'%3E%3Cfilter id='n' x='0' y='0' width='100%25' height='100%25'%3E%3CfeTurbulence type='fractalNoise' baseFrequency='.7' numOctaves='2' seed='7' stitchTiles='stitch'/%3E%3CfeColorMatrix values='0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 .17 0 0 0 -.0765'/%3E%3C/filter%3E%3Crect width='200' height='200' filter='url%28%23n%29'/%3E%3C/svg%3E\")"
---
# Open iOS Web Shell

The page is the fixed shore. It opens on the journal's alpine lake in cool twilight light (`--light`) across obsidian, with the working tab bar sitting on the waterline and no phone frame anywhere. Four centered chapters on alternating white and soft paper prove draft recovery, let the visitor run the browser simulation, give both install steps, and state the facts and limits. The page then lifts off a quiet black horizon where only the chosen tab casts one reflection into the water.

## The page

Every chapter is one centered thought with one wider proof under it.

| Part | Ground | What it shows | Why |
| --- | --- | --- | --- |
| Hero | Black | The journal's `lake.svg` spanning the full width in twilight light. The editable note floats cleanly above a bright native tab bar resting on the exact waterline, with one reflection below the active tab. **Restart the page** runs the labeled browser simulation: the page clears and the saved draft returns. | The tab bar is the fixed shore. The page above it can end and return without moving the bar. |
| Story | White | Three pinned static states: **Draft saved**, **Page restarts**, **Draft restored**. The tab bar and revision 4 stay in the same place across all three frames. | Keeping the bar and revision aligned turns the wipe into a single state change instead of three slides. |
| Demo | Soft | Four centered choices (**Restart**, **Switch tabs**, **Foreign link**, **Late message**) above one flat working journal on a white frame, with the client readout and copyable code below. | The visitor edits the draft and tests the hard cases without a phone bezel or a black demo box. |
| Start | White | A centered three-step stack: pinned npm and SwiftPM installs, `index.html`, and `NoteApp.swift`. | Both the web client and the Swift package are required to use the shell. |
| Facts | Soft | Four value-first numbers (`1–5 Native tabs`, `2 Bridge versions`, `iOS 16+`, `65,536 bytes`), the test source line, one centered limit, links to compatibility and comparison, and the license row with a folded source-test panel. | The limit sits at the same reading level as the numbers. |
| Last frame | Black | A quiet night horizon spanning the frame. The three tab markers rest along the waterline at large scale, and only the chosen tab lights one vertical reflection into the dark water. | Pulling back from the hero turns the waterline into the whole scene and keeps the lower half clear for the closing line and Swift example link. |

## Rules

| Rule | Why | Scope | Escape |
| --- | --- | --- | --- |
| Use Instrument Sans at normal width for text (weight 500 for the promise and closing line) and Fragment Mono for code. | One editorial voice across the sibling projects. | Site and comparison | None. |
| Keep the middle chapters free of color. Links, buttons and labels are ink on `#ffffff` and `#f5f5f5`. | Twilight light belongs only to the obsidian hero and footer. | Story, demo, start, facts, comparison | `lake.svg` is product content and keeps muted natural tones. |
| Never draw a phone frame, bezel, card, or tilted 3D plane. | The lake, waterline and tab bar carry the meaning at viewport scale. | Whole site | None. |
| Lock `lake.svg` waterline (`y=107` of `170`) to the tab bar and keep the bar still when the page ends. | That stillness is the core contract of the package. | Hero, story, demo | None. |
| Keep every scroll-story state static with no inputs or visitor text. | Scrolling reveals prepared proof; live typing belongs in the hero and unpinned demo. | `#story` | None. |
| Run the shipped TypeScript client for every live result, and state plainly that the app side is simulated in memory. | No UIKit or WKWebView runs in a browser, and only drafts handed to the shell return. | Hero and demo | If a script fails, show the still picture and say so. |
| Move only `.footer-light` (40px) on the footer reveal. Keep buttons disabled until their script is ready, and add no loops or ambient float. | Calm, direct transitions with zero clutter or shaders. | Whole site | None. |
| Never send example addresses or typed journal text to the network. | A visitor can type private text. | Hero and demo | None. |

## Shared parts

The top of `site/styles.css` (above the `Scene` comment) and all of `site/family-motion.js` are shared across the nine open-source projects by the same author. Only `--light` (`#cfe2ea`) and the scene tokens in `:root` are customized for this repository.

Colors, type, space, and motion live in the first `:root` block of `site/styles.css`. The YAML frontmatter above mirrors them, and `site/check.mjs` verifies the match and contrast ratios. Follow [the contribution guide](CONTRIBUTING.md) for the build and audit commands.

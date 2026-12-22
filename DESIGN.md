---
tokens:
  --font: "\"Inter\", -apple-system, BlinkMacSystemFont, \"Segoe UI\", system-ui, sans-serif"
  --display: "\"Instrument Sans\", var(--font)"
  --mono: "ui-monospace, \"SF Mono\", SFMono-Regular, Menlo, Consolas, monospace"
  --bg: "#f7f9fc"
  --surface: "#ffffff"
  --text: "#0f172a"
  --text-2: "#475569"
  --accent: "#0284c7"
  --accent-text: "#0369a1"
  --accent-fill: "#0369a1"
  --accent-on: "#ffffff"
  --sky: "#0369a1"
  --teal: "#047565"
  --indigo: "#4f46bc"
  --berry: "#ad3267"
  --case: "#10131a"
  --alloy: "#909cae"
  --well: "#03060a"
  --line: "color-mix(in srgb, var(--text) 14%, var(--surface))"
  --line-strong: "color-mix(in srgb, var(--text) 32%, var(--surface))"
  --nav-frost: "color-mix(in srgb, var(--bg) 82%, transparent)"
  --glass: "color-mix(in srgb, var(--surface) 78%, transparent)"
  --wash: "color-mix(in srgb, var(--accent) 9%, var(--surface))"
  --wrap: "1120px"
  --wrap-wide: "1240px"
  --gutter: "clamp(16px, 4vw, 40px)"
  --section: "clamp(72px, 9vw, 128px)"
  --head-gap: "clamp(28px, 3.6vw, 44px)"
  --tabs-gap: "clamp(18px, 2vw, 26px)"
  --radius-control: "10px"
  --radius-shot: "14px"
  --frame-inset: "6px"
  --radius-frame: "20px"
  --radius-tab-rail: "12px"
  --radius-tab: "9px"
  --radius-track: "8px"
  --radius-thumb: "4px"
  --frost: "blur(18px) saturate(1.6)"
  --ease-out: "cubic-bezier(0.23, 1, 0.32, 1)"
  --ease-in-out: "cubic-bezier(0.77, 0, 0.175, 1)"
  --ease-hover: "cubic-bezier(0.4, 0, 0.2, 1)"
  --fade: "transparent, rgb(0 0 0 / .043), rgb(0 0 0 / .156), rgb(0 0 0 / .316), rgb(0 0 0 / .5), rgb(0 0 0 / .684), rgb(0 0 0 / .844), rgb(0 0 0 / .957), black"
---
# Open iOS Web Shell

Use the edges of a glass viewport to frame a working field journal. The phone shows the change the reader makes; the inspector explains what crossed the bridge. Use the same journal and original lake illustration for the closing keyboard experiment.

## Rules

| Rule | Why | Scope | Escape |
| --- | --- | --- | --- |
| Do use Instrument Sans for display type and Inter for controls. | Keep long identifiers legible. | Site and comparison | Use the system monospace stack for code and bridge messages. |
| Do keep the slate ground light by default. Use the text accent for small links. | The brighter blue is a control color, not body ink. | Both themes and every swatch | Device hardware has its own neutral colors. |
| Do derive the inspector from reader results. | The native host is simulated, not running on the device. | Every demo | Explain unsupported operations instead of emitting an invented success. |
| Don't send example URLs or journal text to the network. | A visitor can type private text. | Journal and failure cases | None; use synthetic examples in documentation. |
| Don't put animated backgrounds in the middle sections. | Keep the bridge counters and commands readable. | Landing page | Two MIT WebGL surfaces at the ends, with CSS fallback. |
| Keep the navigation inert at both ends. | Avoid covering the title and inspector. | Fixed navigation | On tall screens where the entire footer fits, retire it at the scroll limit. |
| Keep screen, inspector and links separate. | Keep all controls reachable on short and narrow displays. | Footer | Stack at 1120px and below. |

The phone uses in-memory warm tab state. The browser adapter uses syncViewportCSS for v2 and maps a legacy bottom inset for v1. The Swift package owns actual navigation and origin trust. Follow [the contribution guide](CONTRIBUTING.md) for the build and audit commands.

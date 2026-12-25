# Growth Learnings — Open iOS Web Shell

Marketing-only growth operating log for the Open iOS Web Shell landing site (`https://phil8-li.github.io/open-ios-web-shell/`).
This document is never published to GitHub Pages or bundled into `@phil8-li/open-ios-web-shell` or the `WebShell` Swift package.

---

## 1. Funnel Math & Source of Truth

| Stage | Metric | Exact Formula (Numerator / Denominator) | Source of Truth |
| --- | --- | --- | --- |
| Acquisition | Traffic by channel | Unique pageviews segmented by `source:<val>`, `campaign:<val>`, and preserved `utm_source` / `utm_medium` / `utm_campaign` / `utm_content` | GoatCounter |
| Intent | Simulator & deep reading engagement | `engaged:30s / visits`, `scroll:50 / visits`, `demo:interaction / visits` | GoatCounter |
| Activation (Primary) | Developer setup & clone/install activation | `(copy:clone-commands + copy:test-commands + copy:install-commands + download:tarball + download:zip + download:dmg) / visits` | GoatCounter |
| Activation (Secondary) | Source & comparison exploration | `(click:github-repo + click:compare + click:docs + click:releases) / visits` | GoatCounter |
| Downstream Proof | Organic iOS/web adoption | GitHub repo unique visitors, referrers, git clones, stars, and Swift package release/tag pulls | GitHub Insights / Releases |
| Search Visibility | Organic search discovery | Queries, impressions, clicks, and CTR for `https://phil8-li.github.io/open-ios-web-shell/` | Google Search Console |

**Tracked event contract (`site/track.js`)**:
- First-touch: `source:<clean_source>`, `campaign:<clean_campaign>`
- Primary conversions: `copy:clone-commands`, `copy:test-commands`, `copy:install-commands`, `copy:snippet`, `download:tarball`, `download:zip`, `download:dmg`
- Secondary exploration: `click:github-repo`, `click:releases`, `click:compare`, `click:docs`
- Engagement: `demo:interaction` (`.hero .pair`, `#demo`, `.footer-stage`), `scroll:50`, `scroll:90`, `engaged:30s`

---

## 2. Standardized UTM Link Matrix

Base landing URL: `https://phil8-li.github.io/open-ios-web-shell/`
Keep GoatCounter **"ignore query strings" OFF** so `window.goatcounter.path` retains the four standard UTM keys.

| Channel | `utm_source` | `utm_medium` | Ready-to-Use URL |
| --- | --- | --- | --- |
| X (Twitter) | `x` | `social` | `https://phil8-li.github.io/open-ios-web-shell/?utm_source=x&utm_medium=social&utm_campaign=oiws-launch-v1&utm_content=post-01` |
| LinkedIn | `linkedin` | `social` | `https://phil8-li.github.io/open-ios-web-shell/?utm_source=linkedin&utm_medium=social&utm_campaign=oiws-launch-v1&utm_content=post-01` |
| Hacker News | `hn` | `community` | `https://phil8-li.github.io/open-ios-web-shell/?utm_source=hn&utm_medium=community&utm_campaign=oiws-launch-v1&utm_content=show-hn` |
| Reddit | `reddit` | `community` | `https://phil8-li.github.io/open-ios-web-shell/?utm_source=reddit&utm_medium=community&utm_campaign=oiws-launch-v1&utm_content=iosdev-post` |
| Ruanyifeng Weekly | `ruanyifeng` | `newsletter` | `https://phil8-li.github.io/open-ios-web-shell/?utm_source=ruanyifeng&utm_medium=newsletter&utm_campaign=oiws-launch-v1&utm_content=weekly-issue` |
| GitHub README | `github_readme` | `referral` | `https://phil8-li.github.io/open-ios-web-shell/?utm_source=github_readme&utm_medium=referral&utm_campaign=oiws-launch-v1&utm_content=readme-hero` |
| Directories / Awesome lists | `directory` | `referral` | `https://phil8-li.github.io/open-ios-web-shell/?utm_source=directory&utm_medium=referral&utm_campaign=oiws-launch-v1&utm_content=swift-listing` |

---

## 3. Hard Judgment Rules

1. **Boldness bar (`>= 20%` relative lift)**: Only prioritize conversion experiments expected to deliver at least **+20% relative activation lift** (or unblock measurable distribution/indexing). Skip cosmetic micro-tweaks.
2. **One hypothesis per PR**: Isolate each change to a single measurable hypothesis so wins and regressions stay attributable.
3. **Honest sample-size gate**: Wait at least **7 full days** AND at least **100 visits** (or **30 conversion events**) before calling `KEEP` or `REVERT`. Below threshold, record `EARLY SIGNAL` and focus on objective UX/friction fixes.
4. **Zero-fabrication rule**: Never invent numbers, extrapolate tiny samples, or report unverified metrics.
5. **Non-negotiable product & quality firewall**:
   - **Zero runtime analytics**: Never add tracking or telemetry to `Sources/`, `Example/`, `src/`, `dist/`, `Tests/`, or `package.json#files`.
   - **Performance & AEO gates**: Every PR must keep `site/track.js` < 2,900 B (< 3 KB), pass `node site/check.mjs` (static site budget < 600 KB), `node site/aeo-gen.mjs --check`, `node site/aeo-audit.mjs`, and `node site/track-smoke.mjs`.

---

## 4. Experiment Ledger

| ID | Date | Lane (A:Conversion / B:Dist-AEO) | Channel/UTM | Hypothesis | Predicted Lift | PR URL | Target Metric | Window | Baseline | Result | Delta | Prediction Accuracy | Verdict (KEEP / REVERT / INCONCLUSIVE / EARLY SIGNAL) | Distilled Rule |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| EXP-001 | 2026-12-24 | B:Dist-AEO | All (`source:*`, `campaign:*`) | Ship cookieless `site/track.js` (safe no-op until owner sets site code), multi-size `site/favicon.ico` (16/32/48), and generator-backed `site/llms-full.txt` to enable funnel measurement and single-file LLM ingestion with zero first-view JS bloat | Measurement baseline + full-doc AEO surface | Pending PR (`feat/cookieless-tracking-growth`) | Activation rate & Search/AI citations | PENDING OWNER GOATCOUNTER CODE | — | — | — | — | PENDING OWNER GOATCOUNTER CODE | Defer `track.js` after `load` via dynamic import; exclude `entity.json` and smoke scripts from Pages staging |

---

## 5. Proven Rules, Do Not Repeat & Initial ICE-Ranked Experiment Queue

### Proven Rules
- *(Baseline guardrail)* Post-`load` dynamic import of `site/track.js` preserves the static site budget (< 600 KB) and zero-cookie, DNT-respecting attribution.
- *(Baseline guardrail)* Generator-backed `site/aeo-gen.mjs` keeps `index.html`, `compare/index.html`, `llms.txt`, `llms-full.txt`, and `sitemap.xml` synchronized and verified in CI.

### Do Not Repeat
- Do not add analytics or telemetry into `Sources/WebShell`, `Example/`, `src/`, or `dist/`.
- Do not publish `site/entity.json`, `site/track-smoke.mjs`, or `docs/growth-learnings.md` to GitHub Pages.

### Initial ICE-Ranked Experiment Queue (Top 5 Repo-Specific Hypotheses)

Scored on **Impact (1–10) × Confidence (1–10) × Ease (1–10)**, each targeting `>= 20%` relative activation lift:

| Rank | ID | Lane | Hypothesis | Target Metric | Impact | Confidence | Ease | ICE Score |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | QUEUE-01 | A:Conversion | Add a copyable Swift Package Manager dependency snippet (`Package.swift` / Xcode package URL) alongside the clone card in `#start` so iOS developers who want to drop `WebShell` straight into an existing Xcode app can copy-paste in one click without cloning the whole repo first. | `(copy:install-commands + copy:clone-commands) / visits` | 9 | 8 | 9 | **648** |
| 2 | QUEUE-02 | A:Conversion | Add a guided 2-step cue directly inside the hero iPhone Bridge Inspector ("1. Click Block Foreign Redirect -> 2. Simulate Web Process Termination") with a post-completion CTA jumping to `#start`, turning passive hero viewers into active `demo:interaction` -> clone converters. | `demo:interaction / visits` & activation rate | 8 | 8 | 8 | **512** |
| 3 | QUEUE-03 | A:Conversion | Surface the macOS simulator 3-command quickstart (`swift test`, `http.server`, `xcodegen generate`) as a dedicated third copy card in `#start` (currently only inside `setup.md`), removing an extra click for Xcode developers evaluating the 5-tab iPhone demo. | `copy:clone-commands / visits` | 8 | 7 | 8 | **448** |
| 4 | QUEUE-04 | B:Dist-AEO | Expand `compare/index.html` and `compare/index.md` with an explicit comparison row and FAQ for Capacitor / Ionic / Hotwire Native (Turbo Native) vs `WebShell` so developers searching "lightweight WKWebView tab bar alternative to Capacitor" land directly on `/compare/`. | Organic search clicks & `click:compare / visits` | 9 | 7 | 7 | **441** |
| 5 | QUEUE-05 | A:Conversion | Add a "Copy coding-agent integration prompt" button next to the `./setup.md` link in `#start` pointing agents at `./setup.md` and `./llms-full.txt` so teams using coding agents can wire `WebShell` into their existing app immediately. | `(copy:install-commands + click:docs) / visits` | 7 | 7 | 8 | **392** |

---

## 6. Reusable Cross-Project Growth Playbook, Weekly Cycle & Owner Checklist

### Reusable Cross-Project Growth Playbook
- **Firewall first**: Landing pages track marketing conversions only; Swift and TypeScript runtime packages stay 100% telemetry-free.
- **Interactive proof before install**: Let visitors trigger real origin enforcement and web process termination recovery in the simulator before asking them to clone or add the Swift package.
- **Generator-backed AEO**: Emit `llms.txt`, `llms-full.txt`, `index.md`, `setup.md`, `compare/`, `robots.txt`, and `sitemap.xml` from `site/entity.json` and enforce exact parity in CI.
- **UTM discipline**: Always tag outbound social, newsletter, and directory links using the Section 2 matrix so channel activation efficiency stays measurable.

### Autonomous Weekly Growth Cycle (7 Steps)
1. **Read the log**: Review Sections 3–5 of `docs/growth-learnings.md` to avoid repeating failed tests.
2. **Pull fresh exports (stop if missing)**: Export last 7–14 days from GoatCounter, GitHub Traffic/Releases, and Search Console; stop and report if GoatCounter is not yet configured or data is missing.
3. **Score Prediction Accuracy & update verdicts**: Fill `Baseline`, `Result`, `Delta`, `Prediction Accuracy`, and `Verdict` (`KEEP` / `REVERT` / `INCONCLUSIVE` / `EARLY SIGNAL`) for active rows in Section 4.
4. **Diagnose the #1 funnel leak**: Compare `visits -> demo:interaction -> engaged:30s -> copy/download activation -> GitHub clones/stars` to locate the steepest drop-off.
5. **Rank top 3 ICE hypotheses**: Re-score candidate fixes from Section 5 against the #1 leak (`>= 20%` relative lift target).
6. **Execute #1 as a single-hypothesis draft PR**: Implement cleanly on a feature branch, run the full static, AEO, unit test, and `track-smoke.mjs` gates, and open a draft PR.
7. **Output a numbers-first brief**: Report exact channel visits, intent rates, primary activation rate, verdict updates, and the single proposed experiment.

### Manual Owner Setup Checklist
- [ ] **GoatCounter activation**: Create a GoatCounter site for `open-ios-web-shell` (or shared portfolio site), set `export const GOATCOUNTER_SITE_CODE = "<your-code>"` in `site/track.js`, and set **"ignore query strings" to OFF** in GoatCounter site settings so UTM parameters are recorded. *(Privacy transparency: first-party `site/track.js` sets zero cookies, reads/writes zero Web Storage, and stays 100% network-, listener-, and storage-free while `GOATCOUNTER_SITE_CODE === ""`. Once enabled, upstream `gc.zgo.at/count.js` sends standard GoatCounter cookieless telemetry — including referrer, screen width, query string, and checks `localStorage.skipgc` for owner opt-out — strictly on the marketing landing site, never inside the Swift or TypeScript runtime.)*
- [ ] **GitHub Social Preview**: Upload `site/og.jpg` (1200×630) in GitHub repository **Settings -> General -> Social preview**.
- [ ] **Google Search Console**: Add a `google-site-verification` meta tag (or DNS verification) for `https://phil8-li.github.io/open-ios-web-shell/` and submit `https://phil8-li.github.io/open-ios-web-shell/sitemap.xml`.

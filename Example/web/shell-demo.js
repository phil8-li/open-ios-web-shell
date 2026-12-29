(function () {
  "use strict";

  const DESTINATIONS = [
    { id: "home", title: "Home", path: "/", file: "./index.html" },
    { id: "guide", title: "Guide", path: "/guide.html", file: "./guide.html" },
    { id: "notes", title: "Notes", path: "/notes.html", file: "./notes.html" },
    { id: "tasks", title: "Tasks", path: "/tasks.html", file: "./tasks.html" },
    { id: "settings", title: "Settings", path: "/settings.html", file: "./settings.html" },
  ];
  const DEST_BY_ID = new Map(DESTINATIONS.map((d) => [d.id, d]));
  const TAB_IDS = new Set(DEST_BY_ID.keys());

  const EVENT_CAPS = Object.assign(Object.create(null), {
    navigate: "navigation",
    navigated: "navigation",
    menu: "menu",
    action: "action",
    lifecycle: "lifecycle",
    insets: "insets",
    theme: "theme",
    viewport: "viewport",
    chrome: "chrome",
  });

  function normalizePathname(pathname) {
    if (!pathname || pathname === "/" || pathname === "/index.html") return "/";
    return pathname;
  }

  function detectInitialTab() {
    const attr = document.body.dataset.tab;
    if (attr && TAB_IDS.has(attr)) return attr;
    const norm = normalizePathname(window.location.pathname);
    for (const dest of DESTINATIONS) {
      if (dest.path === norm) return dest.id;
    }
    return "home";
  }

  // Bounded in-memory draft store (page memory only; does NOT survive real WebContent termination).
  const drafts = new Map();
  const checkedTasks = new Set();
  const MAX_DRAFT_TABS = 5;
  const MAX_DRAFT_BYTES = 65536;
  const MAX_LOG_ENTRIES = 16;
  const textEncoder = typeof TextEncoder === "function" ? new TextEncoder() : null;

  function utf8ByteLength(text) {
    if (textEncoder) return textEncoder.encode(text).length;
    let bytes = text.length;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i);
      if (c < 0x80) continue;
      if (c < 0x800) bytes++;
      else if (c < 0xd800 || c > 0xdfff) bytes += 2;
      else if (c < 0xdc00 && (text.charCodeAt(i + 1) & 0xfc00) === 0xdc00) { bytes += 2; i++; }
      else bytes += 2;
    }
    return bytes;
  }

  // Track epochs that already completed a handshake or were retired when their page ended.
  const handshakedEpochs = new Set();
  const retiredEpochs = new Set();
  let handshakeTimer = null;

  const pageTab = detectInitialTab();
  const state = {
    mode: "connecting", // "connecting" | "native" | "web"
    reason: "pending",
    version: null,
    epoch: "",
    capabilities: new Set(),
    bridge: null,
    lastInboundSeq: null,
    outboundSeq: 0,
    activeTab: pageTab,
    chromeConfirmed: false,
    lifecycle: "active",
    viewport: { width: 0, height: 0, top: 0, right: 0, bottom: 0, left: 0, keyboard: 0 },
    counters: { accepted: 0, droppedStaleEpoch: 0, droppedStaleSeq: 0, droppedMissingCap: 0 },
    log: [],
    // Strictly isolated local simulation state — never mutates real native epoch, bridge, or seq.
    sim: {
      terminated: false,
      recoveries: 0,
      epochCounter: 0,
    },
  };

  // Cached DOM panel elements for shared-WebView in-document rendering.
  const panels = new Map();
  const mainEl = document.getElementById("main");

  function el(tag, attrs, children) {
    const node = document.createElement(tag);
    if (attrs) {
      for (const [k, v] of Object.entries(attrs)) {
        if (k === "className") node.className = v;
        else if (k === "textContent") node.textContent = v;
        else if (k === "hidden") node.hidden = Boolean(v);
        else node.setAttribute(k, String(v));
      }
    }
    if (children) {
      for (const child of children) {
        if (typeof child === "string") node.appendChild(document.createTextNode(child));
        else if (child) node.appendChild(child);
      }
    }
    return node;
  }

  function linkItem(href, text, suffix, opts) {
    const aAttrs = { href, textContent: text };
    if (opts && opts.blank) {
      aAttrs.target = "_blank";
      aAttrs.rel = "noopener noreferrer";
    }
    return el("li", null, [el("a", aAttrs), suffix ? suffix : null]);
  }

  function kvItem(label, field, initial) {
    return el("div", null, [
      el("dt", { textContent: label }),
      el("dd", { "data-field": field, textContent: initial }),
    ]);
  }

  function buildPanel(tab) {
    const wrap = el("div", { className: "shared-panel", "data-panel": tab });

    if (tab === "home") {
      wrap.appendChild(el("section", { className: "card", id: "draft-section" }, [
        el("h1", { textContent: "Field notes" }),
        el("p", { className: "muted", textContent: "No-account demo with no external dependencies. Page-only drafts stay in memory during a session and do not survive a real WebContent termination." }),
        el("label", { for: "home-draft", textContent: "Draft (home — in page memory)" }),
        el("textarea", { id: "home-draft", "data-draft": "", "data-draft-tab": "home", rows: "6", placeholder: "Write an observation…", textContent: drafts.has("home") ? getDraft("home") : "Ridge trail check: clear sky, pack spare battery." }),
        el("p", { className: "muted", "data-draft-status": "", role: "status", textContent: "Max 65,536 UTF-8 bytes. Stored only in page memory (lost on real process restart unless persisted by the host)." }),
        el("div", { className: "row" }, [
          el("button", { type: "button", className: "primary", "data-action": "open-sheet", "data-sheet-id": "quick-actions", textContent: "Open native sheet" }),
          el("button", { type: "button", "data-action": "haptic", "data-haptic-style": "selection", textContent: "Selection haptic" }),
          el("a", { className: "btn-link", href: "#links-section", textContent: "Jump to #links-section" }),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card", id: "links-section" }, [
        el("h2", { textContent: "Navigation & deep-link checks" }),
        el("ul", { className: "links" }, [
          linkItem("./guide.html", "Open Guide in this tab", " (same-origin)"),
          linkItem("./guide.html#back-check", "Open Guide #back-check", " (same-origin fragment)"),
          linkItem("./notes.html?from=deeplink#templates", "Deep-link preview: Notes #templates"),
          linkItem("./tasks.html?filter=open", "Deep-link preview: Open tasks"),
          linkItem("./guide.html#popup-target", "Link of this site that asks for a new window", null, { blank: true }),
          linkItem("https://foreign.example", "Blocked external link"),
          linkItem("https://foreign.example/popup", "Blocked external link that asks for a new window", null, { blank: true }),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card", id: "viewport-section" }, [
        el("h2", { textContent: "Viewport & keyboard safe area" }),
        el("dl", { className: "kv" }, [
          kvItem("Active tab", "activeTab", "home"),
          kvItem("Epoch", "epoch", "none"),
          kvItem("Keyboard", "keyboard", "0px"),
          kvItem("Safe area (T/R/B/L)", "insets", "0/0/0/0px"),
        ]),
        el("div", { className: "row" }, [
          el("button", { type: "button", "data-action": "sim-keyboard", "data-kb": "291", textContent: "Simulate keyboard 291px" }),
          el("button", { type: "button", "data-action": "sim-keyboard", "data-kb": "0", textContent: "Clear keyboard" }),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card" }, [
        el("h2", { textContent: "Recent bridge log" }),
        el("ol", { className: "log", "data-log": "", "aria-live": "polite" }),
      ]));
    } else if (tab === "guide") {
      wrap.appendChild(el("section", { className: "card" }, [
        el("h1", { textContent: "Navigation checks" }),
        el("p", { textContent: "Verify same-origin transitions, fragment jumps, single-step swipe-back gestures, and blocked foreign origins." }),
        el("div", { className: "row" }, [
          el("a", { className: "btn-link", href: "#back-check", textContent: "Jump to #back-check" }),
          el("a", { className: "btn-link", href: "#popup-target", textContent: "Jump to #popup-target" }),
          el("a", { className: "btn-link", href: "#origin-check", textContent: "Jump to #origin-check" }),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card", id: "back-check" }, [
        el("h2", { textContent: "Back gesture & focus check" }),
        el("p", { textContent: "Begin an interactive swipe-back gesture from the left edge, then cancel it halfway. Your committed epoch and typed input must stay intact." }),
        el("label", { for: "guide-draft", textContent: "Scratchpad (guide — in page memory)" }),
        el("textarea", { id: "guide-draft", "data-draft": "", "data-draft-tab": "guide", rows: "4", placeholder: "Type text, start a swipe-back gesture, then cancel it…", textContent: getDraft("guide") }),
        el("p", { className: "muted", "data-draft-status": "", role: "status", textContent: "Max 65,536 UTF-8 bytes (page memory only)." }),
      ]));
      wrap.appendChild(el("section", { className: "card", id: "popup-target" }, [
        el("h2", { textContent: "Popup target" }),
        el("p", { textContent: "When allowSameOriginPopupsInPlace is enabled, a same-origin target=\"_blank\" link loads here without creating a second unmanaged WKWebView." }),
        el("p", null, [el("a", { href: "./", textContent: "Return to Home" })]),
      ]));
      wrap.appendChild(el("section", { className: "card", id: "no-content-check" }, [
        el("h2", { textContent: "Empty response check" }),
        el("p", { textContent: "An HTTP 204 No Content response must end the navigation without replacing this page or showing Retry." }),
        el("ul", { className: "links" }, [
          linkItem("./no-content?delay=500", "Delayed 204 No Content"),
          linkItem("./no-content?delay=500&type=html", "Delayed 204 No Content (HTML header)"),
        ]),
        el("div", { className: "row" }, [
          el("button", { type: "button", "data-action": "reload-page", textContent: "Reload page" }),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card", id: "origin-check" }, [
        el("h2", { textContent: "Origin boundary check" }),
        el("ul", { className: "links" }, [
          linkItem("https://foreign.example", "This external navigation must be blocked"),
          linkItem("https://foreign.example/redirect", "External redirect target (blocked)"),
          linkItem("./notes.html", "Open Notes (same-origin allowed)"),
        ]),
      ]));
    } else if (tab === "notes") {
      const notesSection = el("section", { className: "card", id: "latest" }, [
        el("h1", { textContent: "Draft editor" }),
        el("p", { className: "muted", textContent: "Each tab has its own note. In the app, this editor saves its draft with the page client, so the text survives a killed page and an app restart." }),
        el("div", { className: "card", "data-draft-restore": "", hidden: true, role: "region", "aria-label": "Saved draft" }, [
          el("p", { "data-draft-restore-text": "" }),
          el("div", { className: "row" }, [
            el("button", { type: "button", className: "primary", "data-draft-apply": "", textContent: "Use saved draft" }),
            el("button", { type: "button", "data-draft-dismiss": "", textContent: "Keep current text" }),
          ]),
        ]),
        el("div", { className: "card", "data-draft-conflict": "", hidden: true, role: "alert" }, [
          el("p", { "data-draft-conflict-text": "" }),
          el("div", { className: "row" }, [
            el("button", { type: "button", className: "primary", "data-conflict-keep-saved": "", textContent: "Use saved draft" }),
            el("button", { type: "button", "data-conflict-overwrite": "", textContent: "Replace saved draft" }),
          ]),
        ]),
        el("label", { for: "notes-draft", textContent: "Draft (notes)" }),
        el("textarea", { id: "notes-draft", "data-draft": "", "data-draft-tab": "notes", rows: "7", placeholder: "Capture offline field notes…", textContent: drafts.has("notes") ? getDraft("notes") : "Sample log:\n- North creek gauge: 1.4 m\n- Canopy visibility: high" }),
        el("p", { className: "muted", "data-draft-status": "", role: "status", "aria-live": "polite", textContent: "Max 65,536 UTF-8 bytes (in page memory only, without the page client)." }),
        el("div", { className: "row" }, [
          el("button", { type: "button", "data-action": "open-sheet", "data-sheet-id": "note-info", textContent: "Note info sheet" }),
          el("button", { type: "button", "data-share-note": "", hidden: true, textContent: "Share note" }),
          el("button", { type: "button", "data-action": "clear-drafts", "data-clear-saved-draft": "", textContent: "Clear draft" }),
        ]),
      ]);
      wrap.appendChild(notesSection);
      wrap.appendChild(el("section", { className: "card", id: "templates" }, [
        el("h2", { textContent: "Deep-link anchor: Templates" }),
        el("ul", { className: "links" }, [
          linkItem("./notes.html#latest", "Jump to #latest"),
          linkItem("./tasks.html#checklist", "Open Tasks checklist"),
          linkItem("./#draft-section", "Back to Home draft"),
        ]),
      ]));
      import("./notes-client.js")
        .then((mod) => {
          if (mod && typeof mod.attachNotesClient === "function") {
            mod.attachNotesClient(notesSection, { tab: "notes", coversPage: false });
          }
        })
        .catch(() => {});
    } else if (tab === "tasks") {
      const items = [
        "Type a draft on Home, open all 5 tabs, and return.",
        "Follow a link to another page and a link within a page.",
        "Tap the external link on Home and confirm that it is blocked.",
        "Start and cancel a swipe-back gesture without losing focus.",
        "Confirm that the web tab bar stays until the app shows its own.",
        "Trigger Retry after stopping and restarting the local server.",
      ];
      const list = el("ul", { className: "task-list" }, items.map((labelText, idx) => {
        const key = `task-${idx}`;
        const cb = el("input", { type: "checkbox", "data-task": key });
        cb.checked = checkedTasks.has(key);
        return el("li", null, [el("label", null, [cb, el("span", { textContent: labelText })])]);
      }));
      wrap.appendChild(el("section", { className: "card", id: "checklist" }, [
        el("h1", { textContent: "Verification checklist" }),
        el("p", { className: "muted", textContent: "Local checklist with synthetic items. No account or remote sync." }),
        list,
      ]));
      wrap.appendChild(el("section", { className: "card" }, [
        el("h2", { textContent: "Quick note & sheet" }),
        el("label", { for: "tasks-draft", textContent: "Task note (tasks — in page memory)" }),
        el("textarea", { id: "tasks-draft", "data-draft": "", "data-draft-tab": "tasks", rows: "4", placeholder: "Add follow-up items…", textContent: getDraft("tasks") }),
        el("p", { className: "muted", "data-draft-status": "", role: "status", textContent: "Max 65,536 UTF-8 bytes (page memory only)." }),
        el("div", { className: "row" }, [
          el("button", { type: "button", "data-action": "open-sheet", "data-sheet-id": "task-filters", textContent: "Filter sheet" }),
          el("button", { type: "button", "data-action": "haptic", "data-haptic-style": "success", textContent: "Success haptic" }),
        ]),
      ]));
    } else {
      wrap.appendChild(el("section", { className: "card" }, [
        el("h1", { textContent: "Bridge & chrome diagnostics" }),
        el("p", { className: "muted", textContent: "The web tab bar at the bottom hides only after the app says that its own tab bar is on screen." }),
        el("dl", { className: "kv" }, [
          kvItem("Active tab", "activeTab", "settings"),
          kvItem("Epoch", "epoch", "none"),
          kvItem("Capabilities", "capabilities", "none"),
          kvItem("Lifecycle", "lifecycle", "active"),
          kvItem("Accepted", "accepted", "0"),
          kvItem("Stale epoch drops", "droppedStaleEpoch", "0"),
          kvItem("Stale seq drops", "droppedStaleSeq", "0"),
          kvItem("Missing cap drops", "droppedMissingCap", "0"),
          kvItem("Sim recoveries", "recoveries", "0"),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card" }, [
        el("h2", { textContent: "Stale-epoch & recovery simulation" }),
        el("p", { className: "muted", textContent: "Strictly isolated local UI simulation. Does not kill WebKit, re-post a real handshake, or alter real native sequence watermarks." }),
        el("div", { className: "row" }, [
          el("button", { type: "button", "data-action": "sim-stale-epoch", textContent: "Simulate stale-epoch drop" }),
          el("button", { type: "button", "data-action": "sim-dup-seq", textContent: "Simulate duplicate seq drop" }),
          el("button", { type: "button", "data-action": "check-chrome-policy", textContent: "Check chrome takeover state" }),
        ]),
        el("div", { className: "row" }, [
          el("button", { type: "button", "data-action": "sim-terminate", textContent: "Simulate process termination" }),
          el("button", { type: "button", className: "primary", "data-action": "sim-recover", textContent: "Simulate recovery" }),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card" }, [
        el("h2", { textContent: "Native sheet & deep links" }),
        el("div", { className: "row" }, [
          el("button", { type: "button", "data-action": "open-sheet", "data-sheet-id": "settings-about", textContent: "About sheet" }),
          el("button", { type: "button", "data-action": "haptic", "data-haptic-style": "warning", textContent: "Warning haptic" }),
          el("a", { className: "btn-link", href: "./?reset=1", textContent: "Deep link: Home" }),
          el("a", { className: "btn-link", href: "./notes.html?from=settings#templates", textContent: "Deep link: Notes" }),
        ]),
      ]));
      wrap.appendChild(el("section", { className: "card" }, [
        el("h2", { textContent: "Event log" }),
        el("ol", { className: "log", "data-log": "", "aria-live": "polite" }),
      ]));
    }
    return wrap;
  }

  function initInitialPanel() {
    if (!mainEl) return;
    // Wrap the server/static HTML page's existing sections as the cached panel for pageTab.
    const existing = el("div", { className: "shared-panel", "data-panel": pageTab });
    while (mainEl.firstChild) {
      existing.appendChild(mainEl.firstChild);
    }
    mainEl.appendChild(existing);
    panels.set(pageTab, existing);
  }

  function captureVisibleDrafts() {
    for (const editor of document.querySelectorAll("textarea[data-draft]")) {
      const tab = editor.dataset.draftTab;
      if (tab && TAB_IDS.has(tab)) saveDraft(tab, editor.value);
    }
  }

  function activateDestinationPanel(tab) {
    if (!TAB_IDS.has(tab) || !mainEl) return false;
    captureVisibleDrafts();

    let target = panels.get(tab);
    if (!target) {
      target = buildPanel(tab);
      mainEl.appendChild(target);
      panels.set(tab, target);
    }
    for (const [id, panel] of panels) {
      panel.hidden = id !== tab;
    }
    // Cached DOM panels remain mounted while hidden, so leave their textarea values
    // untouched on return (never overwrite or truncate a user's live edit).

    const dest = DEST_BY_ID.get(tab);
    if (dest) {
      document.body.dataset.tab = tab;
      document.title = `${dest.title} — Field Workspace`;
      const brand = document.querySelector(".brand");
      if (brand) brand.textContent = `Field Workspace · ${dest.title}`;
      const banner = target.querySelector("[data-shared-banner]");
      if (banner) {
        if (tab === pageTab) {
          banner.hidden = true;
        } else {
          banner.hidden = false;
          banner.textContent = `Shared-WebView mode: rendering "${dest.title}" in-document while keeping drafts in page memory.`;
        }
      }
      if (window.location.protocol === "http:" || window.location.protocol === "https:") {
        const currentNorm = normalizePathname(window.location.pathname);
        if (currentNorm !== dest.path) {
          try {
            window.history.replaceState(null, "", dest.path);
          } catch {
            // Ignore restricted history contexts.
          }
        }
      }
    }
    return true;
  }

  function renderLogs() {
    for (const list of document.querySelectorAll("[data-log]")) {
      list.textContent = "";
      if (state.log.length === 0) {
        list.appendChild(el("li", { textContent: "Ready (web controls stay visible until native v2 confirms chrome takeover)." }));
        continue;
      }
      for (const entry of state.log) {
        list.appendChild(el("li", { textContent: entry }));
      }
    }
  }

  function pushLog(text) {
    state.log.unshift(text);
    if (state.log.length > MAX_LOG_ENTRIES) state.log.length = MAX_LOG_ENTRIES;
    renderLogs();
  }

  function saveDraftDetailed(tab, value) {
    const text = String(value);
    const bytes = utf8ByteLength(text);
    if (!TAB_IDS.has(tab)) {
      return { ok: false, reason: "unknown-destination", bytes, maxEntryBytes: MAX_DRAFT_BYTES, evictedKey: null, preservedPrevious: false };
    }
    const hadPrevious = drafts.has(tab);
    if (bytes > MAX_DRAFT_BYTES) {
      return { ok: false, reason: "oversize", bytes, maxEntryBytes: MAX_DRAFT_BYTES, evictedKey: null, preservedPrevious: hadPrevious };
    }
    drafts.delete(tab);
    let evictedKey = null;
    if (drafts.size >= MAX_DRAFT_TABS) {
      evictedKey = drafts.keys().next().value;
      drafts.delete(evictedKey);
    }
    drafts.set(tab, text);
    return { ok: true, reason: null, bytes, maxEntryBytes: MAX_DRAFT_BYTES, evictedKey, preservedPrevious: false };
  }

  function saveDraft(tab, value) {
    return saveDraftDetailed(tab, value).ok;
  }

  function getDraft(tab) {
    return drafts.get(tab) || "";
  }

  function applyViewportCSS() {
    const style = document.documentElement.style;
    for (const key of ["width", "height", "top", "right", "bottom", "left", "keyboard"]) {
      style.setProperty(`--webshell-${key}`, `${state.viewport[key]}px`);
    }
  }

  function shouldHideWebChrome() {
    return (
      !state.sim.terminated &&
      state.mode === "native" &&
      state.version === 2 &&
      state.capabilities.has("chrome") &&
      state.chromeConfirmed
    );
  }

  function updateUI() {
    const modeBadge = document.querySelector("[data-badge-mode]");
    if (modeBadge) {
      if (state.sim.terminated) {
        modeBadge.textContent = "Process: terminated (sim)";
        modeBadge.dataset.tone = "bad";
      } else if (state.mode === "native") {
        modeBadge.textContent = `Bridge: native v${state.version}`;
        modeBadge.dataset.tone = "ok";
      } else if (state.mode === "connecting") {
        modeBadge.textContent = "Bridge: waiting…";
        modeBadge.dataset.tone = "warn";
      } else {
        modeBadge.textContent = `Bridge: web (${state.reason})`;
        modeBadge.dataset.tone = "warn";
      }
    }

    const chromeBadge = document.querySelector("[data-badge-chrome]");
    const hideChrome = shouldHideWebChrome();
    if (chromeBadge) {
      if (state.sim.terminated) {
        chromeBadge.textContent = "Chrome: web (sim terminated)";
        chromeBadge.dataset.tone = "bad";
      } else if (hideChrome) {
        chromeBadge.textContent = "Chrome: native confirmed";
        chromeBadge.dataset.tone = "ok";
      } else if (state.mode === "native" && state.version === 2 && state.capabilities.has("chrome")) {
        chromeBadge.textContent = "Chrome: web (awaiting confirm)";
        chromeBadge.dataset.tone = "warn";
      } else {
        chromeBadge.textContent = "Chrome: web controls visible";
        chromeBadge.dataset.tone = "";
      }
    }

    const webTabs = document.querySelector("[data-web-chrome]");
    if (webTabs) {
      webTabs.hidden = hideChrome;
      document.body.dataset.chromeTakenOver = hideChrome ? "true" : "false";
      for (const link of webTabs.querySelectorAll("a[data-dest]")) {
        if (link.dataset.dest === state.activeTab) {
          link.setAttribute("aria-current", "page");
        } else {
          link.removeAttribute("aria-current");
        }
      }
    }

    const setField = (name, value) => {
      for (const node of document.querySelectorAll(`[data-field="${name}"]`)) {
        node.textContent = String(value);
      }
    };
    setField("epoch", state.epoch || "none");
    setField("activeTab", state.activeTab);
    setField("capabilities", state.capabilities.size ? [...state.capabilities].join(", ") : "none");
    setField("lifecycle", state.lifecycle);
    setField("keyboard", `${state.viewport.keyboard}px`);
    setField("insets", `${state.viewport.top}/${state.viewport.right}/${state.viewport.bottom}/${state.viewport.left}px`);
    setField("accepted", state.counters.accepted);
    setField("droppedStaleEpoch", state.counters.droppedStaleEpoch);
    setField("droppedStaleSeq", state.counters.droppedStaleSeq);
    setField("droppedMissingCap", state.counters.droppedMissingCap);
    setField("recoveries", state.sim.recoveries);

    applyViewportCSS();
    renderLogs();
  }

  function nextSeq() {
    state.outboundSeq += 1;
    return state.outboundSeq;
  }

  function isSafeSeq(value) {
    return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
  }

  function isInset(value) {
    return typeof value === "number" && Number.isFinite(value) && value >= 0 && value <= 1000;
  }

  function isDimension(value) {
    return typeof value === "number" && Number.isFinite(value) && value >= 0 && value <= 16384;
  }

  function postToNative(message) {
    if (state.mode !== "native" || !state.bridge) return false;
    try {
      state.bridge.postMessage(message);
      return true;
    } catch {
      return false;
    }
  }

  function stopHandshakeTimer() {
    if (handshakeTimer !== null) {
      window.clearInterval(handshakeTimer);
      handshakeTimer = null;
    }
  }

  function retireNativeSession(reason) {
    stopHandshakeTimer();
    if (state.epoch) retiredEpochs.add(state.epoch);
    state.mode = "web";
    state.reason = reason;
    state.bridge = null;
    state.version = null;
    state.epoch = "";
    state.capabilities = new Set();
    state.chromeConfirmed = false;
    state.lastInboundSeq = null;
    updateUI();
  }

  function handleNativeMessage(raw) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) return;
    if (state.mode !== "native") return;
    if (raw.epoch !== state.epoch) {
      state.counters.droppedStaleEpoch += 1;
      pushLog(`DROP stale epoch (${String(raw.epoch)}) for ${String(raw.type)}`);
      updateUI();
      return;
    }
    if (raw.version !== state.version) return;
    const type = raw.type;
    if (typeof type !== "string" || !Object.hasOwn(EVENT_CAPS, type)) return;
    const reqCap = EVENT_CAPS[type];
    if (!state.capabilities.has(reqCap)) {
      state.counters.droppedMissingCap += 1;
      pushLog(`DROP missing capability "${reqCap}" for ${type}`);
      updateUI();
      return;
    }
    const seq = raw.seq;
    if (state.version === 2 && !isSafeSeq(seq)) return;
    if (seq !== undefined) {
      if (!isSafeSeq(seq) || (state.lastInboundSeq !== null && seq <= state.lastInboundSeq)) {
        state.counters.droppedStaleSeq += 1;
        pushLog(`DROP stale/dup seq (${String(seq)}) for ${type}`);
        updateUI();
        return;
      }
    }

    // Validate full payload BEFORE advancing state.lastInboundSeq so invalid high-seq
    // messages can never poison the watermark and block later valid events.
    if (type === "navigate") {
      if (typeof raw.tab !== "string" || !TAB_IDS.has(raw.tab)) return;
      if (!activateDestinationPanel(raw.tab)) return;
      if (seq !== undefined) state.lastInboundSeq = seq;
      state.activeTab = raw.tab;
      state.counters.accepted += 1;
      updateUI();
      // Acknowledge only after the destination panel has been rendered and activated.
      const ack = { version: state.version, epoch: state.epoch, type: "navigated", tab: raw.tab };
      if (seq !== undefined) ack.seq = seq;
      postToNative(ack);
      pushLog(`ACCEPT navigate -> ${raw.tab} (rendered, ack sent)`);
    } else if (type === "chrome" && state.version === 2) {
      if (raw.status !== "confirmed" && raw.status !== "released") return;
      if (seq !== undefined) state.lastInboundSeq = seq;
      state.chromeConfirmed = raw.status === "confirmed";
      state.counters.accepted += 1;
      pushLog(`ACCEPT chrome -> ${raw.status}`);
    } else if (type === "viewport" && state.version === 2) {
      if (!isDimension(raw.width) || !isDimension(raw.height) || !isDimension(raw.keyboard)) return;
      if (!isInset(raw.top) || !isInset(raw.right) || !isInset(raw.bottom) || !isInset(raw.left)) return;
      if (seq !== undefined) state.lastInboundSeq = seq;
      state.viewport = {
        width: raw.width,
        height: raw.height,
        top: raw.top,
        right: raw.right,
        bottom: raw.bottom,
        left: raw.left,
        keyboard: raw.keyboard,
      };
      state.counters.accepted += 1;
      pushLog(`ACCEPT viewport kb=${raw.keyboard}px`);
    } else if (type === "insets") {
      if (!isInset(raw.top) || !isInset(raw.right) || !isInset(raw.bottom) || !isInset(raw.left)) return;
      if (seq !== undefined) state.lastInboundSeq = seq;
      state.viewport.top = raw.top;
      state.viewport.right = raw.right;
      state.viewport.bottom = raw.bottom;
      state.viewport.left = raw.left;
      state.viewport.keyboard = raw.bottom;
      state.counters.accepted += 1;
      pushLog(`ACCEPT insets bottom=${raw.bottom}px`);
    } else if (type === "lifecycle") {
      if (raw.state !== "active" && raw.state !== "inactive" && raw.state !== "background") return;
      if (seq !== undefined) state.lastInboundSeq = seq;
      state.lifecycle = raw.state;
      state.counters.accepted += 1;
      pushLog(`ACCEPT lifecycle -> ${raw.state}`);
    } else if (type === "theme" || type === "menu" || type === "action") {
      if (seq !== undefined) state.lastInboundSeq = seq;
      state.counters.accepted += 1;
      pushLog(`ACCEPT ${type}`);
    } else {
      return;
    }
    updateUI();
  }

  function negotiateBridge(candidate) {
    if (!candidate || typeof candidate !== "object") return false;
    if (candidate.platform !== "ios") return false;
    if (typeof candidate.epoch !== "string" || candidate.epoch.length === 0) return false;
    if (retiredEpochs.has(candidate.epoch) || handshakedEpochs.has(candidate.epoch)) {
      return "stale-epoch";
    }
    if (typeof candidate.postMessage !== "function") return false;
    if (!Array.isArray(candidate.capabilities)) return false;
    const offered = Array.isArray(candidate.supportedVersions)
      ? candidate.supportedVersions
      : [candidate.version];
    const common = offered.filter((v) => v === 1 || v === 2);
    if (common.length === 0) return "unsupported-version";
    if (!candidate.capabilities.includes("navigation")) return false;

    const version = Math.max(...common);
    const epoch = candidate.epoch;
    handshakedEpochs.add(epoch);
    try {
      candidate.postMessage({
        version,
        epoch,
        type: "handshake",
        supportedVersions: [1, 2],
      });
    } catch {
      handshakedEpochs.delete(epoch);
      return false;
    }

    state.mode = "native";
    state.reason = "connected";
    state.version = version;
    state.epoch = epoch;
    state.capabilities = new Set(candidate.capabilities.filter((c) => typeof c === "string"));
    state.bridge = candidate;
    state.lastInboundSeq = null;
    state.outboundSeq = 0;
    state.chromeConfirmed = false;
    pushLog(`HANDSHAKE v${version} epoch=${epoch.slice(0, 12)}`);
    updateUI();
    return true;
  }

  function startHandshake() {
    stopHandshakeTimer();
    const initial = negotiateBridge(window.__webShellBridge);
    if (initial === true) return;
    if (initial === "unsupported-version" || initial === "stale-epoch") {
      state.mode = "web";
      state.reason = initial;
      pushLog(`FALLBACK ${initial}`);
      updateUI();
      return;
    }

    const deadline = Date.now() + 1500;
    handshakeTimer = window.setInterval(() => {
      const outcome = negotiateBridge(window.__webShellBridge);
      if (outcome === true) {
        stopHandshakeTimer();
      } else if (outcome === "unsupported-version" || outcome === "stale-epoch") {
        stopHandshakeTimer();
        state.mode = "web";
        state.reason = outcome;
        pushLog(`FALLBACK ${outcome}`);
        updateUI();
      } else if (Date.now() >= deadline) {
        stopHandshakeTimer();
        state.mode = "web";
        state.reason = window.__webShellBridge ? "timeout" : "missing-bridge";
        pushLog(`FALLBACK ${state.reason} (web controls remain visible)`);
        updateUI();
      }
    }, 50);
  }

  function bindControls() {
    captureVisibleDrafts();

    document.addEventListener("input", (event) => {
      const target = event.target;
      if (!(target instanceof HTMLTextAreaElement) || !target.hasAttribute("data-draft")) return;
      if (target.dataset.clientManaged === "true") return;
      const tab = target.dataset.draftTab || state.activeTab;
      const result = saveDraftDetailed(tab, target.value);
      const panel = target.closest(".shared-panel") || document;
      const status = panel.querySelector("[data-draft-status]");
      if (status) {
        status.textContent = result.ok
          ? `Saved in page memory (${result.bytes.toLocaleString("en-US")} / 65,536 UTF-8 bytes) for "${tab}"${result.evictedKey ? ` (evicted "${result.evictedKey}")` : ""}.`
          : `Not saved (${result.reason}): ${result.bytes.toLocaleString("en-US")} / 65,536 UTF-8 bytes exceeds limit (${result.preservedPrevious ? "previous draft preserved in memory; " : ""}editor text kept without truncation).`;
      }
    });

    document.addEventListener("change", (event) => {
      const target = event.target;
      if (!(target instanceof HTMLInputElement) || target.type !== "checkbox") return;
      const key = target.dataset.task;
      if (!key) return;
      if (target.checked) checkedTasks.add(key);
      else checkedTasks.delete(key);
    });

    document.addEventListener("click", (event) => {
      const btn = event.target instanceof Element ? event.target.closest("[data-action]") : null;
      if (!btn) return;
      const action = btn.dataset.action;

      if (action === "open-sheet") {
        const sheetId = btn.dataset.sheetId || "quick-actions";
        const sent =
          state.version === 2 &&
          state.capabilities.has("sheet") &&
          postToNative({
            version: 2,
            epoch: state.epoch,
            type: "sheet",
            id: sheetId,
            detents: ["medium", "large"],
            seq: nextSeq(),
          });
        pushLog(sent ? `POST sheet -> ${sheetId}` : "SHEET unavailable (requires native v2 + sheet capability)");
      } else if (action === "haptic") {
        const style = btn.dataset.hapticStyle || "selection";
        const sent =
          state.version === 2 &&
          state.capabilities.has("haptics") &&
          postToNative({
            version: 2,
            epoch: state.epoch,
            type: "haptic",
            style,
            seq: nextSeq(),
          });
        pushLog(sent ? `POST haptic -> ${style}` : "HAPTIC unavailable (requires native v2 + haptics capability)");
      } else if (action === "sim-stale-epoch") {
        // Isolated simulation: never mutates real native sequence watermarks.
        state.counters.droppedStaleEpoch += 1;
        pushLog("SIM DROP stale epoch (stale-epoch-000); real session unchanged");
      } else if (action === "sim-dup-seq") {
        state.counters.droppedStaleSeq += 1;
        pushLog("SIM DROP duplicate seq; real watermark unchanged");
      } else if (action === "sim-terminate") {
        state.sim.terminated = true;
        pushLog("SIM WebContent terminated -> web tab bar preview restored (real native session untouched)");
      } else if (action === "sim-recover") {
        state.sim.terminated = false;
        state.sim.epochCounter += 1;
        state.sim.recoveries += 1;
        pushLog(`SIM recovered (#${state.sim.epochCounter}) — no duplicate real handshake sent; real watermark untouched`);
      } else if (action === "check-chrome-policy") {
        if (shouldHideWebChrome()) {
          pushLog("CHROME web bar hidden (native v2 confirmed on active epoch)");
        } else {
          pushLog("CHROME web bar visible (requires native v2 + 'chrome' cap + confirmed message)");
        }
      } else if (action === "sim-keyboard") {
        const kb = Number(btn.dataset.kb || "0");
        state.viewport.keyboard = kb;
        pushLog(`SIM keyboard inset -> ${kb}px`);
      } else if (action === "clear-drafts") {
        drafts.clear();
        for (const editor of document.querySelectorAll("textarea[data-draft]")) {
          if (editor.dataset.clientManaged === "true") continue;
          editor.value = "";
        }
        pushLog("CLEARED in-memory drafts");
      } else if (action === "reload-page") {
        window.location.reload();
      }
      updateUI();
    });
  }

  window.addEventListener("webshell:message", (event) => {
    handleNativeMessage(event.detail);
  });

  // A page that can come back with Back keeps its session: the app knows its epoch again, and sends
  // lifecycle, viewport and chrome anew.
  window.addEventListener("pagehide", (event) => {
    if (!event.persisted) retireNativeSession("pagehide");
  });

  window.addEventListener("pageshow", (event) => {
    if (!event.persisted) return;
    pushLog(`BACK: same page, same session (${state.mode})`);
    updateUI();
  });

  initInitialPanel();
  bindControls();
  updateUI();
  startHandshake();
})();

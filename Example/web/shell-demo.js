(function () {
  "use strict";

  const DESTINATIONS = [
    { id: "home", title: "Home", path: "/index.html" },
    { id: "guide", title: "Guide", path: "/guide.html" },
    { id: "notes", title: "Notes", path: "/notes.html" },
    { id: "tasks", title: "Tasks", path: "/tasks.html" },
    { id: "settings", title: "Settings", path: "/settings.html" },
  ];
  const TAB_IDS = new Set(DESTINATIONS.map((d) => d.id));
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

  // Bounded in-memory draft store (never writes credentials or epochs to persistent storage).
  const drafts = new Map();
  const MAX_DRAFT_TABS = 5;
  const MAX_LOG_ENTRIES = 16;

  const pageTab = document.body.dataset.tab || "home";
  const state = {
    mode: "connecting", // "connecting" | "native" | "web"
    reason: "pending",
    version: null,
    epoch: "",
    capabilities: new Set(),
    bridge: null,
    lastInboundSeq: null,
    outboundSeq: 0,
    activeTab: TAB_IDS.has(pageTab) ? pageTab : "home",
    chromeConfirmed: false,
    lifecycle: "active",
    viewport: { width: 0, height: 0, top: 0, right: 0, bottom: 0, left: 0, keyboard: 0 },
    counters: { accepted: 0, droppedStaleEpoch: 0, droppedStaleSeq: 0, droppedMissingCap: 0, recoveries: 0 },
    log: [],
    simEpochCounter: 1,
    terminated: false,
  };

  function pushLog(text) {
    state.log.unshift(text);
    if (state.log.length > MAX_LOG_ENTRIES) state.log.length = MAX_LOG_ENTRIES;
    const list = document.querySelector("[data-log]");
    if (!list) return;
    list.textContent = "";
    for (const entry of state.log) {
      const li = document.createElement("li");
      li.textContent = entry;
      list.appendChild(li);
    }
  }

  function saveDraft(tab, value) {
    if (!TAB_IDS.has(tab)) return;
    const text = String(value).slice(0, 16384);
    drafts.delete(tab);
    if (drafts.size >= MAX_DRAFT_TABS) {
      drafts.delete(drafts.keys().next().value);
    }
    drafts.set(tab, text);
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
      !state.terminated &&
      state.mode === "native" &&
      state.version === 2 &&
      state.capabilities.has("chrome") &&
      state.chromeConfirmed
    );
  }

  function updateUI() {
    const modeBadge = document.querySelector("[data-badge-mode]");
    if (modeBadge) {
      if (state.terminated) {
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
      if (hideChrome) {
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
      for (const el of document.querySelectorAll(`[data-field="${name}"]`)) {
        el.textContent = String(value);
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
    setField("recoveries", state.counters.recoveries);

    applyViewportCSS();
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
    if (state.mode !== "native" || !state.bridge || state.terminated) return false;
    try {
      state.bridge.postMessage(message);
      return true;
    } catch {
      return false;
    }
  }

  function showSharedPanel(tab) {
    const notice = document.querySelector("[data-shared-banner]");
    if (notice) {
      if (tab === pageTab) {
        notice.hidden = true;
      } else {
        notice.hidden = false;
        notice.textContent = `Shared-WebView mode active: showing logical tab "${tab}" while preserving the committed document and drafts in page memory.`;
      }
    }
    const editor = document.querySelector("textarea[data-draft]");
    if (editor) {
      editor.dataset.draftTab = tab;
      editor.value = getDraft(tab);
      const label = document.querySelector('label[for="' + editor.id + '"]');
      if (label) {
        label.textContent = `Draft (${tab} — in page memory)`;
      }
    }
  }

  function handleNativeMessage(raw) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) return;
    if (state.terminated || state.mode !== "native") return;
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
      state.lastInboundSeq = seq;
    }

    if (type === "navigate") {
      if (typeof raw.tab !== "string" || !TAB_IDS.has(raw.tab)) return;
      state.activeTab = raw.tab;
      state.counters.accepted += 1;
      showSharedPanel(raw.tab);
      const ack = { version: state.version, epoch: state.epoch, type: "navigated", tab: raw.tab };
      if (seq !== undefined) ack.seq = seq;
      postToNative(ack);
      pushLog(`ACCEPT navigate -> ${raw.tab} (ack sent)`);
    } else if (type === "chrome" && state.version === 2) {
      if (raw.status !== "confirmed" && raw.status !== "released") return;
      state.chromeConfirmed = raw.status === "confirmed";
      state.counters.accepted += 1;
      pushLog(`ACCEPT chrome -> ${raw.status}`);
    } else if (type === "viewport" && state.version === 2) {
      if (!isDimension(raw.width) || !isDimension(raw.height) || !isDimension(raw.keyboard)) return;
      if (!isInset(raw.top) || !isInset(raw.right) || !isInset(raw.bottom) || !isInset(raw.left)) return;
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
      state.viewport.top = raw.top;
      state.viewport.right = raw.right;
      state.viewport.bottom = raw.bottom;
      state.viewport.left = raw.left;
      state.viewport.keyboard = raw.bottom;
      state.counters.accepted += 1;
      pushLog(`ACCEPT insets bottom=${raw.bottom}px`);
    } else if (type === "lifecycle") {
      if (raw.state !== "active" && raw.state !== "inactive" && raw.state !== "background") return;
      state.lifecycle = raw.state;
      state.counters.accepted += 1;
      pushLog(`ACCEPT lifecycle -> ${raw.state}`);
    } else if (type === "theme" || type === "menu" || type === "action") {
      state.counters.accepted += 1;
      pushLog(`ACCEPT ${type}`);
    }
    updateUI();
  }

  function negotiateBridge(candidate) {
    if (!candidate || typeof candidate !== "object") return false;
    if (candidate.platform !== "ios") return false;
    if (typeof candidate.epoch !== "string" || candidate.epoch.length === 0) return false;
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
    try {
      candidate.postMessage({
        version,
        epoch,
        type: "handshake",
        supportedVersions: [1, 2],
      });
    } catch {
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
    state.terminated = false;
    pushLog(`HANDSHAKE v${version} epoch=${epoch.slice(0, 12)}`);
    updateUI();
    return true;
  }

  function startHandshake() {
    const initial = negotiateBridge(window.__webShellBridge);
    if (initial === true) return;
    if (initial === "unsupported-version") {
      state.mode = "web";
      state.reason = "unsupported-version";
      pushLog("FALLBACK unsupported-version");
      updateUI();
      return;
    }

    const deadline = Date.now() + 1500;
    const timer = window.setInterval(() => {
      const outcome = negotiateBridge(window.__webShellBridge);
      if (outcome === true) {
        window.clearInterval(timer);
      } else if (outcome === "unsupported-version") {
        window.clearInterval(timer);
        state.mode = "web";
        state.reason = "unsupported-version";
        pushLog("FALLBACK unsupported-version");
        updateUI();
      } else if (Date.now() >= deadline) {
        window.clearInterval(timer);
        state.mode = "web";
        state.reason = window.__webShellBridge ? "timeout" : "missing-bridge";
        pushLog(`FALLBACK ${state.reason} (web controls remain visible)`);
        updateUI();
      }
    }, 50);
  }

  function bindControls() {
    for (const editor of document.querySelectorAll("textarea[data-draft]")) {
      const tab = editor.dataset.draftTab || state.activeTab;
      if (editor.value) saveDraft(tab, editor.value);
      editor.addEventListener("input", () => {
        const targetTab = editor.dataset.draftTab || state.activeTab;
        saveDraft(targetTab, editor.value);
        const status = document.querySelector("[data-draft-status]");
        if (status) status.textContent = `Saved in page memory (${editor.value.length} chars) for "${targetTab}".`;
      });
    }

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
        if (state.mode === "native") {
          handleNativeMessage({
            version: state.version,
            epoch: "stale-epoch-000",
            type: "navigate",
            tab: "settings",
            seq: (state.lastInboundSeq || 0) + 1,
          });
        } else {
          state.counters.droppedStaleEpoch += 1;
          pushLog("SIM DROP stale epoch (plain web mode)");
        }
      } else if (action === "sim-dup-seq") {
        if (state.mode === "native" && state.lastInboundSeq !== null) {
          handleNativeMessage({
            version: state.version,
            epoch: state.epoch,
            type: "insets",
            top: 0,
            right: 0,
            bottom: 0,
            left: 0,
            seq: state.lastInboundSeq,
          });
        } else {
          state.counters.droppedStaleSeq += 1;
          pushLog("SIM DROP duplicate seq");
        }
      } else if (action === "sim-terminate") {
        state.terminated = true;
        state.chromeConfirmed = false;
        state.epoch = "";
        pushLog("SIM WebContent terminated -> chrome released, web tab bar restored");
      } else if (action === "sim-recover") {
        state.simEpochCounter += 1;
        state.terminated = false;
        state.counters.recoveries += 1;
        state.chromeConfirmed = false;
        if (state.mode === "native" && window.__webShellBridge) {
          negotiateBridge(window.__webShellBridge);
        } else {
          state.epoch = `sim-epoch-${state.simEpochCounter}`;
        }
        const editor = document.querySelector("textarea[data-draft]");
        if (editor) editor.value = getDraft(state.activeTab);
        pushLog(`SIM recovered -> ${state.epoch || "web"} (draft intact, chrome awaits confirm)`);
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
          editor.value = "";
        }
        pushLog("CLEARED in-memory drafts");
      }
      updateUI();
    });
  }

  window.addEventListener("webshell:message", (event) => {
    handleNativeMessage(event.detail);
  });

  bindControls();
  updateUI();
  startHandshake();
})();

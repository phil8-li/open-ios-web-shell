export const SUPPORTED_PROTOCOL_VERSIONS = [1, 2];
export const EVENT_CAPABILITY = {
    navigate: "navigation",
    navigated: "navigation",
    menu: "menu",
    action: "action",
    lifecycle: "lifecycle",
    insets: "insets",
    theme: "theme",
};
export const STRUCTURED_CAPABILITY = {
    haptic: "haptics", sheet: "sheet", viewport: "viewport", chrome: "chrome",
};
const KNOWN_VERSIONS = new Set(SUPPORTED_PROTOCOL_VERSIONS);
const LOOPBACK_HOSTS = new Set(["localhost", "127.0.0.1", "::1", "[::1]"]);
const HEX_COLOR_RE = /^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$/;
function isKnownVersion(value) {
    return typeof value === "number" && Number.isInteger(value) && KNOWN_VERSIONS.has(value);
}
function isPlainObject(value) {
    return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}
/** Negotiates the highest mutually supported protocol version between peer and local versions. */
export function negotiateProtocolVersion(peer, local = SUPPORTED_PROTOCOL_VERSIONS) {
    const localSet = new Set(local.filter(isKnownVersion));
    if (localSet.size === 0)
        return null;
    let peerVersions = [];
    if (typeof peer === "number") {
        if (!Number.isInteger(peer))
            return null;
        peerVersions = [peer];
    }
    else if (Array.isArray(peer)) {
        if (peer.length === 0 || !peer.every((v) => typeof v === "number" && Number.isInteger(v))) {
            return null;
        }
        peerVersions = [...peer];
    }
    else if (isPlainObject(peer)) {
        if (peer.supportedVersions !== undefined) {
            if (!Array.isArray(peer.supportedVersions) ||
                peer.supportedVersions.length === 0 ||
                !peer.supportedVersions.every((v) => typeof v === "number" && Number.isInteger(v))) {
                return null;
            }
            if (peer.version !== undefined && (typeof peer.version !== "number" || !Number.isInteger(peer.version))) {
                return null;
            }
            peerVersions = [...peer.supportedVersions];
        }
        else if (typeof peer.version === "number" && Number.isInteger(peer.version)) {
            peerVersions = [peer.version];
        }
        else {
            return null;
        }
    }
    else {
        return null;
    }
    let best = null;
    for (const version of peerVersions) {
        if (isKnownVersion(version) && localSet.has(version)) {
            if (best === null || version > best)
                best = version;
        }
    }
    return best;
}
export function readIOSBridge(value, options) {
    return inspectBridge(value, options?.supportedVersions, options?.requiredCapabilities)?.bridge ?? null;
}
// Read the document identity once, including when the host exposes it through a getter.
function inspectBridge(value, versions, required = ["navigation"]) {
    if (!isPlainObject(value) || value.platform !== "ios")
        return null;
    const { epoch, capabilities, version, postMessage } = value;
    if (typeof epoch !== "string" || !epoch || !Array.isArray(capabilities) ||
        !capabilities.every(key => typeof key === "string" && key.length > 0) ||
        !required.every(cap => capabilities.includes(cap)) || typeof postMessage !== "function" ||
        typeof version !== "number" || !Number.isInteger(version))
        return null;
    const selected = versions ? negotiateProtocolVersion({ version, supportedVersions: value.supportedVersions }, versions)
        : version === 1 ? 1 : null;
    if (!selected)
        return null;
    return {
        bridge: value, epoch, version: selected,
        capabilities: [...capabilities], postMessage,
    };
}
/** Validates an injected bridge and negotiates the highest common protocol version (v1/v2). */
export function negotiateIOSBridge(value, options) {
    const result = inspectBridge(value, options?.supportedVersions ?? SUPPORTED_PROTOCOL_VERSIONS, options?.requiredCapabilities);
    if (!result)
        return null;
    const { bridge, version, capabilities } = result;
    return { bridge, version, capabilities };
}
export function currentMessage(value, epoch, options) {
    if (!epoch || !isPlainObject(value))
        return null;
    const message = value;
    if (message.epoch !== epoch)
        return null;
    const allowed = options?.version ?? 1;
    if (Array.isArray(allowed)) {
        return isKnownVersion(message.version) && allowed.includes(message.version) ? message : null;
    }
    return message.version === allowed ? message : null;
}
/** Builds a type guard accepting only the configured non-empty destination IDs. */
export function createTabGuard(ids) {
    const allowed = new Set();
    for (const id of ids) {
        if (typeof id === "string" && id.length > 0)
            allowed.add(id);
    }
    return (tab) => typeof tab === "string" && allowed.has(tab);
}
// Do not let WHATWG normalization erase unsafe bytes or an empty user/port.
function cleanURL(raw, start = 0) {
    for (let i = start; i < raw.length; i++) {
        const c = raw.charCodeAt(i);
        if (c <= 32 || c === 127 || c === 92)
            return false;
    }
    return true;
}
function validAuthority(raw) {
    const separator = raw.indexOf("://");
    if (separator < 1 || raw.indexOf(":") !== separator)
        return false;
    const start = separator + 3;
    let end = start;
    for (; end < raw.length; end++) {
        const c = raw.charCodeAt(end);
        if (c === 47 || c === 63 || c === 35)
            break;
        // Reject userinfo and encoded host characters before URL() decodes them.
        if (c === 64 || c === 37)
            return false;
    }
    return end > start && raw.charCodeAt(end - 1) !== 58;
}
function parseCanonicalTrustedOrigin(raw, options) {
    if (typeof raw !== "string" || raw.length === 0)
        return null;
    if (!cleanURL(raw) || !validAuthority(raw))
        return null;
    let parsed;
    try {
        parsed = new URL(raw);
    }
    catch {
        return null;
    }
    const scheme = parsed.protocol.slice(0, -1).toLowerCase();
    if (scheme !== "https" && scheme !== "http")
        return null;
    if (parsed.username !== "" || parsed.password !== "")
        return null;
    if (parsed.search !== "" || parsed.hash !== "" || parsed.pathname !== "/")
        return null;
    const rawHost = parsed.hostname.toLowerCase();
    if (!rawHost)
        return null;
    if (rawHost.startsWith(".") || rawHost.endsWith(".") || rawHost.includes(".."))
        return null;
    if (!/^[a-z0-9.[\]:-]+$/.test(rawHost))
        return null;
    const loopback = LOOPBACK_HOSTS.has(rawHost);
    const allowLoopback = options?.allowLoopback === true;
    if (scheme === "https") {
        if (loopback)
            return null;
        if (!/^[a-z0-9.-]+$/.test(rawHost))
            return null;
        const labels = rawHost.split(".");
        const tld = labels[labels.length - 1];
        if (labels.length < 2 || !tld || !/^[a-z]/.test(tld))
            return null;
    }
    else if (!(allowLoopback && loopback)) {
        return null;
    }
    const defaultPort = scheme === "https" ? 443 : 80;
    const port = parsed.port === "" ? defaultPort : Number(parsed.port);
    if (!Number.isInteger(port) || port < 1 || port > 65535)
        return null;
    const authorityHost = rawHost.includes(":") && !rawHost.startsWith("[") ? `[${rawHost}]` : rawHost;
    const canonical = `${scheme}://${authorityHost}${port === defaultPort ? "" : `:${port}`}`;
    if (raw !== canonical)
        return null;
    return { scheme, host: authorityHost, port };
}
/**
 * TypeScript parity helper for Swift `ShellConfig.permits(_:)` / `WebOrigin.trusts(_:)`.
 * Validates that `trustedOrigin` is canonical and checks that `url` matches its scheme,
 * host, and effective port (matching explicit `:443` / `:80` default ports) with no credentials.
 * Note: JavaScript checks are advisory only and never establish native trust.
 */
export function isValidOrigin(url, trustedOrigin, options) {
    if (typeof trustedOrigin !== "string")
        return false;
    const loopback = options?.allowLoopback === true;
    if (recent?.raw === trustedOrigin && recent.loopback === loopback) {
        return matchesOrigin(url, trustedOrigin, recent.parsed);
    }
    // Two independent shells often alternate. Avoid allocating even a lookup key on that path.
    if (previousOrigin?.raw === trustedOrigin && previousOrigin.loopback === loopback) {
        const hit = previousOrigin;
        previousOrigin = recent;
        recent = hit;
        hit.used = ++access;
        return matchesOrigin(url, trustedOrigin, hit.parsed);
    }
    const key = `${loopback ? "1" : "0"}\0${trustedOrigin}`;
    let entry = origins.get(key);
    if (!entry) {
        const parsed = parseCanonicalTrustedOrigin(trustedOrigin, { allowLoopback: loopback });
        if (!parsed)
            return false;
        entry = { raw: trustedOrigin, parsed, loopback, used: 0 };
        // A tiny LRU: pay for eviction only on misses, never churn Map slots on reads.
        if (origins.size === 16) {
            let oldest = Infinity, victim = "";
            for (const [name, item] of origins) {
                if (item.used < oldest) {
                    oldest = item.used;
                    victim = name;
                }
            }
            origins.delete(victim);
        }
        origins.set(key, entry);
    }
    entry.used = ++access;
    previousOrigin = recent;
    recent = entry;
    return matchesOrigin(url, trustedOrigin, entry.parsed);
}
const origins = new Map();
let recent, previousOrigin;
let access = 0;
/** Compile a trusted origin once. Invalid configuration fails closed. */
export function createOriginMatcher(trustedOrigin, options) {
    const parsed = parseCanonicalTrustedOrigin(trustedOrigin, options);
    return (url) => parsed !== null && matchesOrigin(url, trustedOrigin, parsed);
}
function matchesOrigin(url, raw, trusted) {
    if (typeof url !== "string" && !(url instanceof URL))
        return false;
    if (typeof url === "string") {
        if (url === raw)
            return true;
        // An exact match already proves the prefix is clean; scan the rest just once.
        if (url.indexOf(raw) === 0) {
            let end = raw.length;
            if (url.charCodeAt(end) === 58) {
                if (trusted.scheme === "https" && trusted.port === 443 && url.startsWith(":443", end))
                    end += 4;
                else if (trusted.scheme === "http" && trusted.port === 80 && url.startsWith(":80", end))
                    end += 3;
            }
            const boundary = url.charCodeAt(end);
            if (end === url.length || boundary === 47 || boundary === 63 || boundary === 35)
                return cleanURL(url, end);
        }
        if (!cleanURL(url) || !validAuthority(url))
            return false;
    }
    let parsed;
    try {
        parsed = url instanceof URL ? url : new URL(url);
    }
    catch {
        return false;
    }
    if (parsed.username !== "" || parsed.password !== "")
        return false;
    const scheme = parsed.protocol.slice(0, -1).toLowerCase();
    if (scheme !== trusted.scheme)
        return false;
    const rawHost = parsed.hostname.toLowerCase();
    const host = rawHost.includes(":") && !rawHost.startsWith("[") ? `[${rawHost}]` : rawHost;
    if (host !== trusted.host)
        return false;
    const defaultPort = scheme === "https" ? 443 : 80;
    const effectivePort = parsed.port === "" ? defaultPort : Number(parsed.port);
    return effectivePort === trusted.port;
}
function isSequence(value) {
    return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}
function isInset(value) {
    return typeof value === "number" && value >= 0 && value <= 1000;
}
function isDimension(value) {
    return typeof value === "number" && value >= 0 && value <= 16384;
}
function isHapticStyle(value) {
    return value === "light" || value === "medium" || value === "heavy" || value === "selection"
        || value === "success" || value === "warning" || value === "error";
}
function isDetent(value) {
    return value === "medium" || value === "large";
}
function parseRequest(event, type, seq) {
    if (type === "haptic") {
        const style = event.style;
        return isHapticStyle(style) ? { type: "haptic", style, seq } : null;
    }
    const { id, detents } = event;
    if (type !== "sheet" || typeof id !== "string" || !id || id.length > 256 ||
        !Array.isArray(detents) || detents.length < 1 || detents.length > 2)
        return null;
    const first = detents[0];
    const second = detents[1];
    if (!isDetent(first))
        return null;
    if (detents.length === 1)
        return { type: "sheet", id, detents: [first], seq };
    if (!isDetent(second) || second === first)
        return null;
    return { type: "sheet", id, detents: [first, second], seq };
}
/** Send only whitelisted fields after v2 negotiation. Native decides whether to act. */
export function postNativeRequest(result, request) {
    if (result.mode !== "native" || result.version !== 2 || !isPlainObject(request))
        return false;
    const seq = request.seq;
    if (!isSequence(seq))
        return false;
    const parsed = parseRequest(request, request.type, seq);
    if (!parsed || !Object.hasOwn(STRUCTURED_CAPABILITY, parsed.type) ||
        !result.capabilities.includes(STRUCTURED_CAPABILITY[parsed.type]))
        return false;
    try {
        result.bridge.postMessage({ version: 2, epoch: result.epoch, ...parsed });
        return true;
    }
    catch {
        return false;
    }
}
/** Apply validated viewport metrics to a host-owned element's style, without accessing the DOM. */
export function syncViewportCSS(style, event) {
    if (!isDimension(event.width) || !isDimension(event.height) || !isDimension(event.keyboard) ||
        !isInset(event.top) || !isInset(event.right) || !isInset(event.bottom) || !isInset(event.left))
        return false;
    for (const key of ["width", "height", "top", "right", "bottom", "left", "keyboard"]) {
        style.setProperty(`--webshell-${key}`, `${event[key]}px`);
    }
    return true;
}
const UNSAFE_CSS = /[\x00-\x1f\x7f;{}\\]|(?:url|expression)\s*\(|\/\*/i;
function parseOptionalTokens(value) {
    if (value === undefined)
        return { ok: true };
    if (!isPlainObject(value))
        return { ok: false };
    const entries = Object.entries(value);
    if (entries.length > 64)
        return { ok: false };
    const result = {};
    for (const [key, val] of entries) {
        if (key.length === 0 ||
            key.length > 64 ||
            key === "__proto__" ||
            key === "constructor" ||
            key === "prototype" ||
            typeof val !== "string" ||
            val.length > 256 || UNSAFE_CSS.test(key) || UNSAFE_CSS.test(val)) {
            return { ok: false };
        }
        result[key] = val;
    }
    return { ok: true, tokens: result };
}
export function readNavigationEvent(value, epoch, acceptsTab, options) {
    return parseEvent(value, epoch, acceptsTab, versionMask(options?.version), options?.capabilities, false);
}
function versionMask(version = 1) {
    if (typeof version === "number")
        return version === 1 || version === 2 ? version : 0;
    return (version.includes(1) ? 1 : 0) | (version.includes(2) ? 2 : 0);
}
function parseEvent(value, epoch, acceptsTab, versions, caps, structured, stats) {
    if (!isPlainObject(value))
        return null;
    const event = value;
    const incoming = event.epoch;
    if (!epoch || incoming !== epoch) {
        if (stats && typeof incoming === "string" && incoming !== epoch)
            stats.droppedStaleEpoch++;
        return null;
    }
    const version = event.version;
    if ((version !== 1 && version !== 2) || !(versions & version))
        return null;
    const { seq, type } = event;
    if (seq !== undefined && !isSequence(seq))
        return null;
    let required;
    let needsExplicitGrant = false;
    if (type === "insets" || type === "action") {
        required = type;
    }
    else if (type === "navigate" || type === "navigated") {
        required = "navigation";
    }
    else if (typeof type !== "string") {
        return null;
    }
    else if (Object.hasOwn(STRUCTURED_CAPABILITY, type)) {
        if (!structured || version !== 2 || seq === undefined)
            return null;
        needsExplicitGrant = true;
        required = STRUCTURED_CAPABILITY[type];
    }
    else {
        if (!Object.hasOwn(EVENT_CAPABILITY, type))
            return null;
        required = EVENT_CAPABILITY[type];
        if (typeof required !== "string")
            return null;
    }
    const permitted = caps instanceof Set ? caps.has(required) : caps?.includes(required) ?? !needsExplicitGrant;
    if (!permitted) {
        if (stats)
            stats.droppedMissingCap++;
        return null;
    }
    if (type === "chrome" && seq !== undefined) {
        const status = event.status;
        return status === "confirmed" || status === "released" ? { type, status, seq } : null;
    }
    if (type === "insets" || type === "viewport") {
        const { top, right, bottom, left } = event;
        if (!isInset(top) || !isInset(right) || !isInset(bottom) || !isInset(left))
            return null;
        if (type === "viewport") {
            const { width, height, keyboard } = event;
            if (!isDimension(width) || !isDimension(height) || !isDimension(keyboard) || seq === undefined)
                return null;
            return { type, top, right, bottom, left, width, height, keyboard, seq };
        }
        return seq === undefined ? { type, top, right, bottom, left } : { type, top, right, bottom, left, seq };
    }
    if (type === "action") {
        const { revision, id } = event;
        if (!isSequence(revision) || typeof id !== "string" || !id || id.length > 256)
            return null;
        return seq === undefined ? { type, revision, id } : { type, revision, id, seq };
    }
    if (type === "navigate" || type === "navigated") {
        const tab = event.tab;
        if (!acceptsTab(tab)) {
            if (stats)
                stats.droppedUnknownTab++;
            return null;
        }
        return seq === undefined ? { type, tab } : { type, tab, seq };
    }
    if (type === "menu")
        return seq === undefined ? { type } : { type, seq };
    if (type === "lifecycle") {
        const state = event.state;
        if (state !== "active" && state !== "inactive" && state !== "background")
            return null;
        return seq === undefined ? { type, state } : { type, state, seq };
    }
    if ((type === "haptic" || type === "sheet") && seq !== undefined)
        return parseRequest(event, type, seq);
    if (type === "theme") {
        if (event.colorScheme !== "system" &&
            event.colorScheme !== "light" &&
            event.colorScheme !== "dark") {
            return null;
        }
        if (event.accentHex !== undefined &&
            (typeof event.accentHex !== "string" || !HEX_COLOR_RE.test(event.accentHex))) {
            return null;
        }
        if (event.backgroundHex !== undefined &&
            (typeof event.backgroundHex !== "string" || !HEX_COLOR_RE.test(event.backgroundHex))) {
            return null;
        }
        const parsedTokens = parseOptionalTokens(event.tokens);
        if (!parsedTokens.ok)
            return null;
        const themeEvent = {
            type: "theme",
            colorScheme: event.colorScheme,
        };
        if (event.accentHex !== undefined)
            themeEvent.accentHex = event.accentHex;
        if (event.backgroundHex !== undefined)
            themeEvent.backgroundHex = event.backgroundHex;
        if (parsedTokens.tokens !== undefined)
            themeEvent.tokens = parsedTokens.tokens;
        if (seq !== undefined)
            themeEvent.seq = seq;
        return themeEvent;
    }
    return null;
}
export function createNavigationEventReader(epoch, acceptsTab, options) {
    const structured = options?.structured === true;
    let activeOptions = options;
    const snapshot = (policy) => policy?.snapshotCapabilities && policy.capabilities ? new Set(policy.capabilities) : undefined;
    let caps = snapshot(options);
    let versions = versionMask(options?.version);
    let generation = 0;
    let lastSeq = null;
    const stats = {
        accepted: 0, droppedStaleEpoch: 0, droppedStaleSeq: 0,
        droppedMissingCap: 0, droppedUnknownTab: 0, coalescedInsets: 0,
    };
    const read = (value) => {
        const started = generation;
        const parsed = parseEvent(value, epoch, acceptsTab, versions, caps ?? activeOptions?.capabilities, structured, stats);
        if (!parsed)
            return null;
        const requireSeq = activeOptions?.requireSeq;
        // User-defined properties and tab guards can reenter the reader. Commit only
        // after validation, against the current generation and current watermark.
        if (started !== generation) {
            stats.droppedStaleEpoch++;
            return null;
        }
        if (parsed.seq === undefined) {
            if (requireSeq)
                return null;
        }
        else {
            if (lastSeq !== null && parsed.seq <= lastSeq) {
                stats.droppedStaleSeq++;
                return null;
            }
            lastSeq = parsed.seq;
        }
        stats.accepted++;
        return parsed;
    };
    const reset = (nextEpoch, nextOptions) => {
        generation++;
        epoch = nextEpoch;
        if (nextOptions !== undefined) {
            activeOptions = nextOptions;
            caps = snapshot(nextOptions);
        }
        versions = versionMask(activeOptions?.version);
        lastSeq = null;
    };
    const readBatch = (values, batch) => {
        const result = [];
        const started = generation;
        const coalesce = batch?.coalesceInsets === true;
        const viewports = batch?.coalesceViewport === true;
        for (const value of values) {
            if (generation !== started)
                break;
            const parsed = read(value);
            if (!parsed)
                continue;
            const previous = result[result.length - 1];
            if (viewports && parsed.type === "viewport" && previous?.type === "viewport") {
                result[result.length - 1] = parsed;
            }
            else if (coalesce && parsed.type === "insets" && previous?.type === "insets") {
                result[result.length - 1] = parsed;
                stats.coalescedInsets++;
            }
            else {
                result.push(parsed);
            }
        }
        return generation === started ? result : [];
    };
    return Object.assign(read, {
        read, reset, readBatch, getEpoch: () => epoch, getLastSeq: () => lastSeq, stats: () => ({ ...stats }),
    });
}
/** Reuse the same reader across bursts so stale/duplicate sequences never cross a batch boundary. */
export function readNavigationBatch(values, reader, options) {
    return reader.readBatch(values, options);
}
/**
 * Manages the web-side bridge handshake with timeout-based fallback to plain web navigation
 * and navigation acknowledgement (`"navigated"`) dispatch.
 */
export function createHandshakeController(options) {
    const timeoutMs = typeof options?.timeoutMs === "number" &&
        Number.isFinite(options.timeoutMs) &&
        options.timeoutMs >= 0
        ? options.timeoutMs
        : 1500;
    const supportedVersions = options?.supportedVersions ?? SUPPORTED_PROTOCOL_VERSIONS;
    const requiredCapabilities = options?.requiredCapabilities ?? ["navigation"];
    let state = "pending";
    let posting = false;
    let disposed = false;
    let result = null;
    let timer = null;
    let resolvePromise;
    const promise = new Promise((resolve) => {
        resolvePromise = resolve;
    });
    const clearTimer = () => {
        if (timer !== null) {
            clearTimeout(timer);
            timer = null;
        }
    };
    const onAbort = () => {
        fallback("aborted");
    };
    const cleanupSignal = () => {
        options?.signal?.removeEventListener("abort", onAbort);
    };
    const fallback = (reason = "timeout") => {
        if (state !== "pending")
            return;
        clearTimer();
        cleanupSignal();
        state = "fallback";
        result = { mode: "web", reason };
        resolvePromise(result);
        try {
            options?.onFallback?.(reason);
        }
        catch {
            // Keep fallback termination deterministic even if the caller's callback throws.
        }
    };
    const acceptBridge = (candidate) => {
        if (disposed || posting || state !== "pending")
            return false;
        if (options?.signal?.aborted) {
            fallback("aborted");
            return false;
        }
        const negotiated = inspectBridge(candidate, supportedVersions, requiredCapabilities);
        if (!negotiated || disposed || state !== "pending")
            return false;
        try {
            posting = true;
            negotiated.postMessage.call(negotiated.bridge, {
                version: negotiated.version,
                epoch: negotiated.epoch,
                type: "handshake",
                supportedVersions: [...supportedVersions],
            });
        }
        catch {
            return false;
        }
        finally {
            posting = false;
        }
        if (disposed || state !== "pending")
            return false;
        if (options?.signal?.aborted) {
            fallback("aborted");
            return false;
        }
        clearTimer();
        cleanupSignal();
        state = "connected";
        result = {
            mode: "native",
            bridge: negotiated.bridge,
            version: negotiated.version,
            epoch: negotiated.epoch,
            capabilities: negotiated.capabilities,
        };
        resolvePromise(result);
        return true;
    };
    const start = (initialBridge) => {
        if (disposed || state !== "pending")
            return promise;
        if (options?.signal?.aborted) {
            fallback("aborted");
            return promise;
        }
        if (initialBridge !== undefined) {
            if (acceptBridge(initialBridge))
                return promise;
            if (state !== "pending")
                return promise;
            if (isPlainObject(initialBridge) &&
                initialBridge.platform === "ios" &&
                typeof initialBridge.version === "number" &&
                negotiateProtocolVersion({
                    version: initialBridge.version,
                    supportedVersions: initialBridge.supportedVersions,
                }, supportedVersions) === null) {
                fallback("unsupported-version");
                return promise;
            }
        }
        if (timeoutMs === 0) {
            fallback("timeout");
            return promise;
        }
        options?.signal?.addEventListener("abort", onAbort, { once: true });
        if (timer === null) {
            timer = setTimeout(() => {
                fallback("timeout");
            }, timeoutMs);
        }
        return promise;
    };
    const acknowledgeNavigation = (tab, seq) => {
        if (disposed || state !== "connected" || result?.mode !== "native")
            return false;
        if (typeof tab !== "string" || tab.length === 0)
            return false;
        if (seq !== undefined && !isSequence(seq))
            return false;
        const message = {
            version: result.version,
            epoch: result.epoch,
            type: "navigated",
            tab,
        };
        if (seq !== undefined)
            message.seq = seq;
        try {
            result.bridge.postMessage(message);
            return true;
        }
        catch {
            return false;
        }
    };
    const dispose = () => {
        if (disposed)
            return;
        disposed = true;
        if (state === "pending") {
            fallback("aborted");
        }
        else {
            clearTimer();
            cleanupSignal();
        }
    };
    return {
        promise,
        start,
        acceptBridge,
        acknowledgeNavigation,
        fallback,
        dispose,
        getState: () => state,
        getResult: () => result,
    };
}
/**
 * Waits for a valid iOS bridge (direct value or async getter) and falls back to plain web mode
 * if the handshake times out, is aborted, or advertises no mutually supported protocol version.
 */
export function waitForBridgeHandshake(source, options) {
    const controller = createHandshakeController(options);
    if (options?.signal?.aborted) {
        controller.fallback("aborted");
        return controller.promise;
    }
    if (typeof source !== "function") {
        const promise = controller.start(source);
        if (controller.getState() === "pending") {
            controller.fallback("missing-bridge");
        }
        return promise;
    }
    const getter = source;
    const pollIntervalMs = typeof options?.pollIntervalMs === "number" &&
        Number.isFinite(options.pollIntervalMs) &&
        options.pollIntervalMs > 0
        ? options.pollIntervalMs
        : 25;
    const readCandidate = () => {
        if (options?.signal?.aborted) {
            controller.fallback("aborted");
            return undefined;
        }
        try {
            return getter();
        }
        catch {
            return undefined;
        }
    };
    const promise = controller.start(readCandidate());
    if (controller.getState() !== "pending")
        return promise;
    const pollTimer = setInterval(() => {
        if (controller.getState() !== "pending") {
            clearInterval(pollTimer);
            return;
        }
        const candidate = readCandidate();
        if (controller.getState() !== "pending") {
            clearInterval(pollTimer);
            return;
        }
        if (candidate != null)
            controller.start(candidate);
        if (controller.getState() !== "pending")
            clearInterval(pollTimer);
    }, pollIntervalMs);
    return promise.finally(() => {
        clearInterval(pollTimer);
    });
}
// UTF-8 bytes between JSON quotes. Unpaired UTF-16 surrogates become six-byte escapes.
function jsonStringBytes(text) {
    let bytes = text.length;
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        if (c < 128) {
            if (c === 34 || c === 92)
                bytes++;
            else if (c < 32)
                bytes += (c >= 8 && c <= 13 && c !== 11) ? 1 : 5;
        }
        else if (c < 0x800)
            bytes++;
        else if (c < 0xd800 || c > 0xdfff)
            bytes += 2;
        else if (c < 0xdc00 && (text.charCodeAt(i + 1) & 0xfc00) === 0xdc00) {
            bytes += 2;
            i++;
        }
        else
            bytes += 5;
    }
    return bytes;
}
// Raw UTF-8 byte length matching TextEncoder and Swift String.utf8.count.
function utf8StringBytes(text) {
    let bytes = text.length;
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        if (c < 0x80)
            continue;
        if (c < 0x800)
            bytes++;
        else if (c < 0xd800 || c > 0xdfff)
            bytes += 2;
        else if (c < 0xdc00 && (text.charCodeAt(i + 1) & 0xfc00) === 0xdc00) {
            bytes += 2;
            i++;
        }
        else
            bytes += 2;
    }
    return bytes;
}
/** In-memory only. The app chooses whether and where to persist a snapshot. */
export function createWarmTabStateStore({ maxTabs = 5, maxEntryBytes = 65536, byteAccounting = "json-entry", } = {}) {
    if (!Number.isSafeInteger(maxTabs) || maxTabs <= 0 ||
        !Number.isSafeInteger(maxEntryBytes) || maxEntryBytes <= 0 ||
        (byteAccounting !== "json-entry" && byteAccounting !== "utf8-draft")) {
        throw new RangeError("Warm tab limits must be positive safe integers");
    }
    const entries = new Map();
    const fixed = '["",{"draft":""}]'.length;
    const measureBytes = (tab, state) => {
        if (byteAccounting === "utf8-draft")
            return utf8StringBytes(state.draft);
        let bytes = fixed + jsonStringBytes(tab) + jsonStringBytes(state.draft);
        if (state.scrollX !== undefined)
            bytes += ',"scrollX":'.length + String(state.scrollX).length;
        if (state.scrollY !== undefined)
            bytes += ',"scrollY":'.length + String(state.scrollY).length;
        return bytes;
    };
    const validate = (tab, state) => {
        if (typeof tab !== "string" || !tab || !isPlainObject(state))
            return null;
        const { draft, scrollX, scrollY } = state;
        if (typeof draft !== "string" ||
            (scrollX !== undefined && !Number.isFinite(scrollX)) ||
            (scrollY !== undefined && !Number.isFinite(scrollY)))
            return null;
        if (byteAccounting === "utf8-draft") {
            if (draft.length > maxEntryBytes)
                return null;
            if (3 * draft.length > maxEntryBytes && utf8StringBytes(draft) > maxEntryBytes)
                return null;
        }
        else {
            if (tab.length > maxEntryBytes || draft.length > maxEntryBytes - tab.length)
                return null;
            // Six bytes per code unit and 25 characters per finite number are upper bounds.
            // For entries near the limit, count the exact same bytes as JSON serialization.
            if (fixed + 6 * (tab.length + draft.length) + 2 * (11 + 25) > maxEntryBytes) {
                if (measureBytes(tab, state) > maxEntryBytes)
                    return null;
            }
        }
        const copy = { draft };
        if (scrollX !== undefined)
            copy.scrollX = scrollX;
        if (scrollY !== undefined)
            copy.scrollY = scrollY;
        return copy;
    };
    const set = (tab, state) => {
        const copy = validate(tab, state);
        if (!copy)
            return false;
        entries.delete(tab);
        if (entries.size >= maxTabs)
            entries.delete(entries.keys().next().value);
        entries.set(tab, copy);
        return true;
    };
    const setDetailed = (tab, state) => {
        if (typeof tab !== "string" || !tab) {
            const draftLen = isPlainObject(state) && typeof state.draft === "string"
                ? (byteAccounting === "utf8-draft" ? utf8StringBytes(state.draft) : measureBytes("", state))
                : 0;
            return {
                ok: false, reason: "invalid-tab", bytes: draftLen, maxEntryBytes,
                evictedKey: null, preservedPrevious: false,
            };
        }
        const hadPrevious = entries.has(tab);
        if (!isPlainObject(state)) {
            return {
                ok: false, reason: "invalid-state", bytes: 0, maxEntryBytes,
                evictedKey: null, preservedPrevious: hadPrevious,
            };
        }
        const { draft, scrollX, scrollY } = state;
        if (typeof draft !== "string" ||
            (scrollX !== undefined && !Number.isFinite(scrollX)) ||
            (scrollY !== undefined && !Number.isFinite(scrollY))) {
            return {
                ok: false, reason: "invalid-state", bytes: 0, maxEntryBytes,
                evictedKey: null, preservedPrevious: hadPrevious,
            };
        }
        const bytes = measureBytes(tab, state);
        if (bytes > maxEntryBytes) {
            return {
                ok: false, reason: "oversize", bytes, maxEntryBytes,
                evictedKey: null, preservedPrevious: hadPrevious,
            };
        }
        const copy = { draft };
        if (scrollX !== undefined)
            copy.scrollX = scrollX;
        if (scrollY !== undefined)
            copy.scrollY = scrollY;
        entries.delete(tab);
        let evictedKey = null;
        if (entries.size >= maxTabs) {
            evictedKey = entries.keys().next().value;
            entries.delete(evictedKey);
        }
        entries.set(tab, copy);
        return {
            ok: true, reason: null, bytes, maxEntryBytes,
            evictedKey, preservedPrevious: false,
        };
    };
    return {
        set,
        setDetailed,
        get(tab) {
            const state = entries.get(tab);
            if (!state)
                return undefined;
            entries.delete(tab);
            entries.set(tab, state);
            return { ...state };
        },
        peek(tab) {
            const state = entries.get(tab);
            return state ? { ...state } : undefined;
        },
        get size() { return entries.size; },
        delete: (tab) => entries.delete(tab),
        clear: () => entries.clear(),
        snapshot: () => Array.from(entries, ([tab, state]) => [tab, { ...state }]),
        restore(snapshot) {
            if (!Array.isArray(snapshot))
                return 0;
            const valid = [];
            for (let i = snapshot.length - 1; i >= 0 && valid.length < maxTabs; i--) {
                const pair = snapshot[i];
                if (!Array.isArray(pair) || pair.length !== 2)
                    continue;
                const [tab, state] = pair;
                const copy = validate(tab, state);
                if (copy)
                    valid.push([tab, copy]);
            }
            if (snapshot.length && !valid.length)
                return 0;
            entries.clear();
            for (const [tab, copy] of valid.reverse()) {
                entries.delete(tab);
                entries.set(tab, copy);
            }
            return entries.size;
        },
    };
}
function originPolicy(origin, options) {
    const primary = createOriginMatcher(origin, options);
    const valid = primary(origin);
    const extra = options?.allowedOrigins?.map(raw => createOriginMatcher(raw, options)) ?? [];
    return (url) => valid && (primary(url) || extra.some(matches => matches(url)));
}
function absoluteURL(raw) {
    if (typeof raw !== "string" || !cleanURL(raw) || !validAuthority(raw))
        return null;
    try {
        const url = new URL(raw);
        return (url.protocol === "https:" || url.protocol === "http:") && !url.username && !url.password ? url : null;
    }
    catch {
        return null;
    }
}
// Check the spelling before URL() can normalize a dot segment or lose a separator.
function safePath(raw) {
    const path = raw.split(/[?#]/, 1)[0];
    if (!path.startsWith("/") || path.includes("//") || !cleanURL(raw) || /%2f|%5c/i.test(path))
        return false;
    try {
        const decoded = decodeURIComponent(path);
        return !/[\x00-\x1f\x7f]/.test(decoded) && !decoded.split("/").some(part => part === ".." || part === ".");
    }
    catch {
        return false;
    }
}
/** Pick the most specific route on a segment boundary; a configured root is the fallback. */
export function resolveDeepLink(url, trustedOrigin, destinations, options) {
    if (typeof url !== "string" || !originPolicy(trustedOrigin, options)(url))
        return null;
    const authority = url.slice(url.indexOf("://") + 3).split(/[?#]/, 1)[0];
    const slash = authority.indexOf("/");
    if (slash >= 0 && !safePath(authority.slice(slash)))
        return null;
    const parsed = absoluteURL(url);
    if (!parsed)
        return null;
    let best = null;
    let length = -1;
    for (const { id, path } of destinations) {
        if (!id || !safePath(path))
            continue;
        const route = new URL(path, trustedOrigin).pathname.replace(/\/$/, "");
        if (route.length > length && (parsed.pathname === route || parsed.pathname.startsWith(route + "/"))) {
            best = id;
            length = route.length;
        }
    }
    return best === null ? null : {
        destinationId: best, path: parsed.pathname, search: parsed.search, hash: parsed.hash, url: parsed.href,
    };
}
export function isSameDocumentNavigation(from, to, options) {
    if (options?.isReload || options?.hasActiveSession === false)
        return false;
    const current = absoluteURL(from), target = absoluteURL(to);
    if (!current || !target)
        return false;
    // Preserve the distinction between no fragment and a trailing empty '#'.
    const base = (url) => url.href.split("#", 1)[0];
    return current.href !== target.href && base(current) === base(target) &&
        (target.href.includes("#") || options?.isBackForward === true);
}
export function classifyPopupIntent(url, trustedOrigin, options) {
    const parsed = absoluteURL(url);
    if (!parsed)
        return { action: "blocked", reason: "invalid-url" };
    return originPolicy(trustedOrigin, options)(url) ? { action: "same-origin", url: parsed.href }
        : { action: "blocked", reason: "untrusted-origin" };
}
/** Fail closed even if a caller supplies an untrusted start URL. */
export function resolveRetryUrl(currentUrl, lastCommittedUrl, startUrl, trustedOrigin, options) {
    const trusted = originPolicy(trustedOrigin, options);
    for (const url of [currentUrl, lastCommittedUrl, startUrl])
        if (url && trusted(url))
            return url;
    return null;
}
const historyLimit = 64;
/**
 * Host-side model, not an authority for WebKit frame identity. Only hand it trusted
 * frame metadata. Attach a fresh bridge with acceptBridge() after each document commit.
 * Times are cumulative: begin → ready is page content; ready → commit is native promotion.
 */
export function createShellLifecycleController(config) {
    const { origin, mode, timeoutMs = 1500, epoch: initialEpoch = "document-0" } = config;
    const destinations = config.destinations.map(({ id, path }) => ({ id, path }));
    const policy = { allowLoopback: config.allowLoopback, allowedOrigins: [...(config.allowedOrigins ?? [])] };
    const trusted = originPolicy(origin, policy);
    const versions = [...(config.supportedVersions ?? SUPPORTED_PROTOCOL_VERSIONS)];
    if ((mode !== "shared" && mode !== "per-tab") || !trusted(origin) ||
        policy.allowedOrigins.some(raw => !createOriginMatcher(raw, policy)(raw)) ||
        destinations.length < 1 || destinations.length > 5 ||
        new Set(destinations.map(d => d.id)).size !== destinations.length ||
        destinations.some(d => typeof d.id !== "string" || !d.id || !safePath(d.path)) ||
        !initialEpoch || !Number.isFinite(timeoutMs) || timeoutMs < 0)
        throw new RangeError("Invalid shell configuration");
    const acceptsTab = createTabGuard(destinations.map(d => d.id));
    const start = new Map(destinations.map(d => [d.id, new URL(d.path, origin).href]));
    const last = new Map();
    const drafts = createWarmTabStateStore({ maxTabs: 5, maxEntryBytes: 65536, byteAccounting: "utf8-draft" });
    const draftCapacityIssues = new Map();
    const clock = config.clock ?? {
        now: () => performance.now(),
        setTimeout: (fn, ms) => globalThis.setTimeout(fn, ms),
        clearTimeout: (id) => globalThis.clearTimeout(id),
    };
    const slotKey = (tab) => mode === "shared" ? "" : tab;
    let activeTab = destinations[0].id;
    last.set(activeTab, start.get(activeTab));
    const failedUrls = new Map();
    let lifecycle = "active";
    let disposed = false;
    let viewport = { width: 0, height: 0, top: 0, right: 0, bottom: 0, left: 0, keyboard: 0 };
    let issued = 0;
    const journal = [];
    let cursor = 0;
    const stacks = new Map();
    const stackKey = (tab) => mode === "shared" ? "" : tab;
    const stack = (tab = activeTab) => {
        const key = stackKey(tab);
        if (!stacks.has(key))
            stacks.set(key, []);
        return stacks.get(key);
    };
    const views = new Set([activeTab]);
    const lastUsed = new Map([[activeTab, 1]]);
    let useCounter = 1;
    const touchTab = (tab) => { lastUsed.set(tab, ++useCounter); };
    const listeners = new Set();
    const metrics = {
        duplicateCommits: 0, staleEpochAccepts: 0, rejectedNonMainFrame: 0, rejectedUnknownTab: 0,
        rejectedOrigin: 0, rejectedStaleEpoch: 0, rejectedCommits: 0, restoredDrafts: 0,
        nativeTransitionMs: 0, pageContentMs: 0, transitionsProcessed: 0,
    };
    const slots = new Map();
    let latestPendingSlotKey = null;
    const createSlot = (key, tab, initial) => ({
        key,
        epoch: initial ? initialEpoch : "",
        url: start.get(tab),
        hasDocument: initial,
        committedTransitionId: 0,
        terminated: false,
        chrome: false,
        focus: null,
        selection: null,
        text: new Map(),
        behind: new Map(),
        lostText: new Set(),
        sheet: null,
        pending: null,
        reader: createNavigationEventReader(initial ? initialEpoch : "", acceptsTab, { structured: true, capabilities: [] }),
        handshake: createHandshakeController({ supportedVersions: versions }),
        timer: undefined,
        version: null,
        lastLossReason: null,
    });
    if (mode === "shared") {
        slots.set("", createSlot("", activeTab, true));
    }
    else {
        for (const d of destinations) {
            slots.set(d.id, createSlot(d.id, d.id, d.id === activeTab));
        }
    }
    const activeSlot = () => slots.get(slotKey(activeTab));
    const recoveryUrlFor = (tab) => {
        const failed = failedUrls.get(tab);
        if (failed)
            return resolveRetryUrl(failed, last.get(tab), start.get(tab), origin, policy);
        const slot = slots.get(slotKey(tab));
        const current = mode === "per-tab" || tab === activeTab ? slot.url : null;
        return resolveRetryUrl(current, last.get(tab), start.get(tab), origin, policy);
    };
    const shouldHideWebControls = () => {
        const slot = activeSlot();
        return !disposed && !slot.terminated && slot.version === 2 && slot.chrome;
    };
    const descriptor = ({ transitionId, epoch, tab, url, kind }) => ({ transitionId, epoch, tab, url, kind });
    const currentPending = () => {
        const slot = activeSlot();
        if (slot.pending)
            return slot.pending;
        if (latestPendingSlotKey !== null) {
            const pending = slots.get(latestPendingSlotKey)?.pending ?? null;
            if (pending && pending.activates)
                return pending;
        }
        return null;
    };
    const getState = () => {
        const slot = activeSlot();
        const pending = currentPending();
        const { top, right, bottom, left, keyboard } = viewport;
        const effectiveBottom = Math.max(bottom, keyboard);
        return {
            activeTab, epoch: slot.epoch, url: slot.url, pending: pending && descriptor(pending),
            lifecycle, terminated: slot.terminated, disposed,
            handshake: slot.version ? "connected" : disposed || slot.terminated ? "fallback" : slot.handshake.getState(),
            version: slot.version, chromeTakeoverConfirmed: shouldHideWebControls(), viewport: { ...viewport }, effectiveBottom,
            insets: { top, right, left, bottom: Math.min(effectiveBottom, 1000) },
            sheet: slot.sheet && { id: slot.sheet.id, detents: [...slot.sheet.detents] }, focus: slot.focus,
            selection: slot.selection && [...slot.selection], backDepth: stacks.get(stackKey(activeTab))?.length ?? 0,
        };
    };
    function notify() {
        for (const listener of [...listeners]) {
            if (listeners.has(listener))
                listener(getState());
        }
    }
    function clearSlotDeadline(slot) {
        if (slot.timer !== undefined)
            clock.clearTimeout(slot.timer);
        slot.timer = undefined;
    }
    function invalidateSlot(slot) {
        clearSlotDeadline(slot);
        slot.handshake.dispose();
        slot.chrome = false;
        slot.version = null;
        slot.reader.reset(slot.epoch, { capabilities: [] });
    }
    function fallbackSlot(slot) {
        if (disposed || slot.terminated)
            return;
        invalidateSlot(slot);
        slot.handshake = createHandshakeController();
        slot.handshake.fallback("timeout");
        notify();
    }
    function fallback() {
        fallbackSlot(activeSlot());
    }
    function beginSlotSession(slot) {
        clearSlotDeadline(slot);
        const session = createHandshakeController({ supportedVersions: versions });
        slot.handshake = session;
        // Own the deadline here rather than starting a second, non-injectable host timer.
        slot.timer = clock.setTimeout(() => {
            if (session === slot.handshake && session.getState() === "pending")
                fallbackSlot(slot);
        }, timeoutMs);
    }
    beginSlotSession(activeSlot());
    function acceptBridge(candidate) {
        const slot = activeSlot();
        const session = slot.handshake;
        if (slot.terminated || disposed || session.getState() !== "pending" || !isPlainObject(candidate))
            return false;
        const identity = candidate.epoch;
        if (identity !== slot.epoch || session !== slot.handshake)
            return false;
        const post = candidate.postMessage;
        if (typeof post !== "function")
            return false;
        const accepted = session.acceptBridge({
            platform: candidate.platform, version: candidate.version, supportedVersions: candidate.supportedVersions,
            capabilities: candidate.capabilities, epoch: identity,
            postMessage: (message) => post.call(candidate, message),
        });
        const result = session.getResult();
        if (!accepted || session !== slot.handshake || result?.mode !== "native" || result.epoch !== slot.epoch)
            return false;
        clearSlotDeadline(slot);
        slot.version = result.version;
        slot.reader.reset(slot.epoch, {
            version: slot.version, capabilities: result.capabilities, snapshotCapabilities: true, requireSeq: slot.version === 2,
        });
        notify();
        return true;
    }
    function record(item, outcome) {
        journal[cursor] = { ...descriptor(item), outcome };
        cursor = (cursor + 1) % historyLimit;
        metrics.transitionsProcessed++;
    }
    function discardSlotPending(slot) {
        if (slot.pending)
            record(slot.pending, "cancelled");
        slot.pending = null;
        if (latestPendingSlotKey === slot.key)
            latestPendingSlotKey = null;
    }
    function interruptLoads(selectingTab, demoteOtherActivates = true) {
        for (const slot of slots.values()) {
            if (!slot.pending || slot.pending.tab === selectingTab)
                continue;
            if (mode === "shared" || slot.pending.kind === "recovery") {
                discardSlotPending(slot);
            }
            else if (demoteOtherActivates) {
                slot.pending.activates = false;
                if (latestPendingSlotKey === slot.key)
                    latestPendingSlotKey = null;
            }
        }
    }
    function findPendingSlot(id, document) {
        for (const slot of slots.values()) {
            if (slot.pending && slot.pending.transitionId === id && slot.pending.epoch === document)
                return slot;
        }
        return null;
    }
    function begin(tab, target, kind) {
        if (disposed || (kind === "recovery" && lifecycle === "background"))
            return null;
        if (!acceptsTab(tab)) {
            metrics.rejectedUnknownTab++;
            return null;
        }
        const next = target ?? last.get(tab) ?? start.get(tab);
        if (!trusted(next)) {
            metrics.rejectedOrigin++;
            return null;
        }
        const activates = (kind === "navigate" || (kind === "back" && mode === "shared")) && tab !== activeTab;
        interruptLoads(tab, activates);
        const slot = slots.get(slotKey(tab));
        discardSlotPending(slot);
        const transitionId = ++issued;
        slot.pending = {
            transitionId, epoch: `${initialEpoch}:${transitionId}`, tab, url: new URL(next).href,
            kind, started: clock.now(), ready: null, activates,
        };
        if (activates || slot.key === slotKey(activeTab))
            latestPendingSlotKey = slot.key;
        const result = descriptor(slot.pending);
        notify();
        return result;
    }
    const beginTransition = (tab, target) => begin(tab, target, "navigate");
    function markReady(id, document) {
        const slot = findPendingSlot(id, document);
        if (!slot || !slot.pending || slot.pending.ready !== null)
            return false;
        slot.pending.ready = clock.now();
        return true;
    }
    function cancelTransition(id, document) {
        const slot = findPendingSlot(id, document);
        if (!slot)
            return false;
        discardSlotPending(slot);
        notify();
        return true;
    }
    function pushLocation(next) {
        // A deep link into a warm tab extends that tab's own stack, not the tab we left.
        const tab = mode === "shared" ? activeTab : next.tab;
        const previous = last.get(tab);
        if (!previous || (tab === next.tab && previous === next.url))
            return;
        const back = stack(tab);
        if (back.length === historyLimit)
            back.shift();
        back.push({ tab, url: previous });
    }
    function commitTransition(id, document) {
        const slot = findPendingSlot(id, document);
        const item = slot?.pending;
        if (!slot || !item || item.ready === null) {
            metrics.rejectedCommits++;
            return false;
        }
        slot.pending = null;
        if (latestPendingSlotKey === slot.key)
            latestPendingSlotKey = null;
        if (id <= slot.committedTransitionId)
            metrics.duplicateCommits++;
        slot.committedTransitionId = id;
        metrics.pageContentMs += Math.max(0, item.ready - item.started);
        metrics.nativeTransitionMs += Math.max(0, clock.now() - item.ready);
        if (item.kind === "back")
            stack(item.tab).pop();
        else if (item.kind === "navigate")
            pushLocation(item);
        const sameDocument = slot.hasDocument && (mode === "per-tab" || activeTab === item.tab) &&
            item.kind !== "recovery" && isSameDocumentNavigation(slot.url, item.url, { hasActiveSession: !slot.terminated, isBackForward: item.kind === "back" });
        if (!sameDocument) {
            invalidateSlot(slot);
            slot.epoch = item.epoch;
            slot.focus = null;
            slot.selection = null;
            if (item.kind !== "recovery") {
                for (const [tab, state] of slot.text)
                    if (slot.behind.get(tab) !== "edited")
                        slot.behind.set(tab, state);
            }
            slot.text.clear();
            slot.sheet = null;
            beginSlotSession(slot);
        }
        if (mode === "shared")
            views.clear();
        if (item.activates) {
            interruptLoads(item.tab, true);
            activeTab = item.tab;
            touchTab(activeTab);
        }
        views.add(item.tab);
        slot.hasDocument = true;
        slot.url = item.url;
        last.set(item.tab, slot.url);
        failedUrls.delete(item.tab);
        slot.terminated = false;
        slot.lastLossReason = null;
        slot.lostText.delete(item.tab);
        if (item.kind === "recovery") {
            draftCapacityIssues.delete(item.tab);
            if (drafts.peek(item.tab))
                metrics.restoredDrafts++;
        }
        record(item, "committed");
        notify();
        return true;
    }
    const finish = (item) => !!item && markReady(item.transitionId, item.epoch) &&
        commitTransition(item.transitionId, item.epoch);
    function switchTab(tab) {
        if (disposed || lifecycle !== "active")
            return false;
        if (!acceptsTab(tab)) {
            metrics.rejectedUnknownTab++;
            return false;
        }
        interruptLoads(tab, true);
        const targetSlot = slots.get(slotKey(tab));
        if (tab === activeTab && !targetSlot.terminated) {
            if (targetSlot.pending)
                cancelTransition(targetSlot.pending.transitionId, targetSlot.pending.epoch);
            return true;
        }
        // In per-tab mode, switching to an already-loaded healthy tab preserves its committed
        // epoch, handshake, chrome state, sequence watermark, focus, and back stack.
        if (mode === "per-tab" && targetSlot.hasDocument && !targetSlot.terminated) {
            activeTab = tab;
            touchTab(tab);
            views.add(tab);
            notify();
            return true;
        }
        return finish(beginTransition(tab));
    }
    function beginBackGesture() {
        const slot = activeSlot();
        const back = stack().at(-1);
        return !slot.pending && !slot.terminated && back ? begin(back.tab, back.url, "back") : null;
    }
    function commitBackGesture(id, document) {
        const slot = findPendingSlot(id, document);
        if (slot?.pending?.kind !== "back")
            return false;
        markReady(id, document);
        return commitTransition(id, document);
    }
    function cancelBackGesture(id, document) {
        const slot = findPendingSlot(id, document);
        return slot?.pending?.kind === "back" && cancelTransition(id, document);
    }
    function handleWebContentTermination() {
        if (disposed)
            return;
        const slot = activeSlot();
        for (const [tab, state] of [...slot.behind, ...slot.text])
            if (state === "edited")
                slot.lostText.add(tab);
        slot.text.clear();
        slot.behind.clear();
        if (slot.pending && slot.pending.kind !== "recovery") {
            failedUrls.set(slot.pending.tab, slot.pending.url);
        }
        discardSlotPending(slot);
        invalidateSlot(slot);
        slot.terminated = true;
        slot.lastLossReason = "process-terminated";
        slot.sheet = null;
        views.delete(activeTab);
        notify();
    }
    function beginRecovery() {
        const slot = activeSlot();
        if (!slot.terminated || lifecycle === "background")
            return null;
        const target = recoveryUrlFor(activeTab);
        return target ? begin(activeTab, target, "recovery") : null;
    }
    function setAppLifecycle(state) {
        if (disposed || (state !== "active" && state !== "inactive" && state !== "background"))
            return false;
        lifecycle = state;
        if (state === "background") {
            for (const slot of slots.values()) {
                if (slot.pending?.kind === "recovery" || slot.pending?.kind === "back") {
                    discardSlotPending(slot);
                }
            }
        }
        notify();
        return true;
    }
    function setViewport({ width, height, top, right, bottom, left, keyboard }) {
        if (disposed || !isDimension(width) || !isDimension(height) || !isDimension(keyboard) ||
            !isInset(top) || !isInset(right) || !isInset(bottom) || !isInset(left))
            return false;
        viewport = { width, height, top, right, bottom, left, keyboard };
        notify();
        return true;
    }
    const setKeyboardInset = (keyboard) => setViewport({ ...viewport, keyboard });
    function setFocus(id, start = 0, end = start) {
        const slot = activeSlot();
        if (disposed || slot.terminated || !isSequence(start) || !isSequence(end) || start > end)
            return false;
        slot.focus = id;
        slot.selection = id === null ? null : [start, end];
        if (id !== null)
            slot.text.set(activeTab, "edited");
        notify();
        return true;
    }
    function openSheet(id, detents) {
        const slot = activeSlot();
        if (disposed || slot.terminated || lifecycle !== "active" || slot.sheet)
            return false;
        const request = parseRequest({ id, detents }, "sheet", 0);
        if (request?.type !== "sheet")
            return false;
        slot.sheet = { id: request.id, detents: request.detents };
        notify();
        return true;
    }
    function dismissSheet() {
        const slot = activeSlot();
        if (disposed || !slot.sheet)
            return false;
        slot.sheet = null;
        notify();
        return true;
    }
    function routeDeepLink(target) {
        const route = resolveDeepLink(target, origin, destinations, policy);
        return !!route && finish(beginTransition(route.destinationId, route.url));
    }
    function handlePopup(target) {
        const intent = classifyPopupIntent(target, origin, policy);
        return intent.action === "same-origin" && finish(beginTransition(activeTab, intent.url));
    }
    function handleIncomingMessage(message, frame) {
        if (disposed)
            return false;
        if (frame?.isMainFrame !== true) {
            metrics.rejectedNonMainFrame++;
            return false;
        }
        if (frame.tab !== undefined) {
            if (!acceptsTab(frame.tab)) {
                metrics.rejectedUnknownTab++;
                return false;
            }
            if (frame.tab !== activeTab) {
                // Shared mode has a single web view belonging only to activeTab; reject any mismatched frame.
                if (mode === "shared")
                    return false;
                if (!isPlainObject(message))
                    return false;
                // Hidden per-tab frames cannot cause visible effects or mutate global lifecycle/viewport;
                // only slot-local chrome release is permitted without crossing into the active tab.
                if (!(message.type === "chrome" && message.status === "released")) {
                    return false;
                }
            }
        }
        const slot = frame.tab !== undefined ? slots.get(slotKey(frame.tab)) : activeSlot();
        if (slot.terminated || !slot.version)
            return false;
        const source = frame.sourceOrigin;
        if (typeof source !== "string" || !trusted(source) || new URL(source).origin !== new URL(slot.url).origin) {
            metrics.rejectedOrigin++;
            return false;
        }
        if (!isPlainObject(message))
            return false;
        const current = slot.epoch;
        if (message.epoch !== current) {
            metrics.rejectedStaleEpoch++;
            return false;
        }
        if (lifecycle !== "active" && message.type !== "lifecycle" &&
            !(message.type === "chrome" && message.status === "released"))
            return false;
        // A busy presenter has not accepted the request. Do not consume its sequence.
        if (slot.sheet && message.type === "sheet")
            return false;
        const event = slot.reader(message);
        if (!event || current !== slot.epoch || disposed || slot.terminated || !slot.version)
            return false;
        if (message.epoch !== slot.epoch)
            metrics.staleEpochAccepts++;
        switch (event.type) {
            case "navigate": return switchTab(event.tab);
            case "chrome":
                slot.chrome = event.status === "confirmed";
                notify();
                return true;
            case "lifecycle": return setAppLifecycle(event.state);
            case "viewport": return setViewport(event);
            case "insets": return setViewport({ ...viewport, ...event, keyboard: 0 });
            case "sheet": return openSheet(event.id, event.detents);
            default: return true;
        }
    }
    function saveDraftDetailed(tab, draft, meta) {
        const bytes = typeof draft === "string" ? utf8StringBytes(draft) : 0;
        if (disposed) {
            return {
                ok: false, reason: "disposed", bytes, maxEntryBytes: 65536,
                evictedKey: null, preservedPrevious: false,
            };
        }
        if (!acceptsTab(tab)) {
            return {
                ok: false, reason: "unknown-destination", bytes, maxEntryBytes: 65536,
                evictedKey: null, preservedPrevious: false,
            };
        }
        const result = drafts.setDetailed(tab, { ...meta, draft });
        if (result.ok) {
            const { text } = slots.get(slotKey(tab));
            if (text.has(tab))
                text.set(tab, "saved");
            draftCapacityIssues.delete(tab);
            if (result.evictedKey)
                draftCapacityIssues.set(result.evictedKey, "draft-capacity-evicted");
        }
        else if (result.reason === "oversize") {
            draftCapacityIssues.set(tab, "draft-capacity-rejected");
        }
        return result;
    }
    function getRecoveryState(tab = activeTab) {
        if (disposed) {
            return {
                tab, memoryState: "unrecoverable-memory", reason: "shell-disposed",
                canRecoverUrl: false, recoveryUrl: null, hasInMemoryDraft: false,
            };
        }
        if (!acceptsTab(tab)) {
            return {
                tab, memoryState: "unrecoverable-memory", reason: "unknown-destination",
                canRecoverUrl: false, recoveryUrl: null, hasInMemoryDraft: false,
            };
        }
        const slot = slots.get(slotKey(tab));
        const hasInMemoryDraft = drafts.peek(tab) !== undefined;
        const recoveryUrl = recoveryUrlFor(tab);
        if (slot.lostText.has(tab)) {
            return {
                tab, memoryState: "unrecoverable-memory", reason: "unsaved-webcontent-lost",
                canRecoverUrl: recoveryUrl !== null, recoveryUrl, hasInMemoryDraft,
            };
        }
        if (slot.terminated) {
            return {
                tab, memoryState: "recoverable-process", reason: slot.lastLossReason ?? "process-terminated",
                canRecoverUrl: recoveryUrl !== null, recoveryUrl, hasInMemoryDraft,
            };
        }
        if (!slot.hasDocument && slot.lastLossReason === "clean-view-evicted") {
            return {
                tab, memoryState: "recoverable-process", reason: "clean-view-evicted",
                canRecoverUrl: recoveryUrl !== null, recoveryUrl, hasInMemoryDraft,
            };
        }
        const issue = draftCapacityIssues.get(tab);
        if (issue) {
            return {
                tab, memoryState: "unrecoverable-memory", reason: issue,
                canRecoverUrl: recoveryUrl !== null, recoveryUrl, hasInMemoryDraft,
            };
        }
        return {
            tab, memoryState: "healthy", reason: "active",
            canRecoverUrl: false, recoveryUrl, hasInMemoryDraft,
        };
    }
    function evictCleanInactive(keeping = 1) {
        if (disposed || mode !== "per-tab")
            return [];
        const keep = Math.max(1, Math.floor(keeping));
        let excess = views.size - keep;
        const oldestFirst = destinations.map(d => d.id).sort((a, b) => (lastUsed.get(a) ?? 0) - (lastUsed.get(b) ?? 0));
        const evicted = [];
        for (const id of oldestFirst) {
            if (excess <= 0)
                break;
            if (id === activeTab || !views.has(id))
                continue;
            const slot = slots.get(id);
            if (slot.pending !== null || slot.text.size + slot.behind.size > 0 || drafts.peek(id) !== undefined)
                continue;
            invalidateSlot(slot);
            slot.hasDocument = false;
            slot.epoch = "";
            slot.terminated = false;
            slot.lastLossReason = "clean-view-evicted";
            slot.focus = slot.selection = null;
            slot.sheet = null;
            views.delete(id);
            stacks.delete(id);
            evicted.push(id);
            excess--;
        }
        if (evicted.length > 0)
            notify();
        return evicted;
    }
    function dispose() {
        if (disposed)
            return;
        disposed = true;
        for (const slot of slots.values()) {
            discardSlotPending(slot);
            invalidateSlot(slot);
            slot.sheet = null;
            slot.focus = slot.selection = null;
            slot.text.clear();
            slot.behind.clear();
            slot.lostText.clear();
        }
        latestPendingSlotKey = null;
        listeners.clear();
        views.clear();
        stacks.clear();
        drafts.clear();
        draftCapacityIssues.clear();
        failedUrls.clear();
    }
    return {
        getState,
        getMetrics: () => {
            let droppedUnknown = 0;
            for (const slot of slots.values())
                droppedUnknown += slot.reader.stats().droppedUnknownTab;
            return { ...metrics, rejectedUnknownTab: metrics.rejectedUnknownTab + droppedUnknown };
        },
        getHistory: () => [...journal.slice(cursor), ...journal.slice(0, cursor)].map(entry => ({ ...entry })),
        subscribe(listener) {
            if (!disposed)
                listeners.add(listener);
            return () => { listeners.delete(listener); };
        },
        getActiveObserverCount: () => listeners.size, getActiveViewCount: () => views.size,
        acceptBridge, shouldHideWebControls, fallback, invalidate: fallback, handleIncomingMessage,
        beginTransition, markReady, commitTransition, cancelTransition, switchTab,
        beginBackGesture, commitBackGesture, cancelBackGesture, handleWebContentTermination, beginRecovery,
        setAppLifecycle, setViewport, setKeyboardInset, setFocus, routeDeepLink, handlePopup, openSheet, dismissSheet,
        saveDraft: (tab, draft, meta) => saveDraftDetailed(tab, draft, meta).ok,
        saveDraftDetailed,
        getDraft: (tab) => drafts.get(tab),
        clearDraft: (tab) => {
            if (disposed)
                return;
            drafts.delete(tab);
            draftCapacityIssues.delete(tab);
            const text = acceptsTab(tab) ? slots.get(slotKey(tab)).text : null;
            if (text?.has(tab))
                text.set(tab, "edited");
        },
        getRecoveryState,
        evictCleanInactive,
        dispose,
    };
}
function virtualClock() {
    let now = 0, serial = 0;
    const timers = new Map();
    return {
        now: () => now,
        setTimeout(callback, ms) {
            timers.set(++serial, { due: now + ms, callback });
            return serial;
        },
        clearTimeout(id) { timers.delete(id); },
        advance(ms) {
            if (!Number.isFinite(ms) || ms < 0)
                throw new RangeError("Expected nonnegative finite milliseconds");
            const until = now + ms;
            // Run in deadline and then insertion order, including timers installed by a callback.
            for (;;) {
                let next, due = Infinity;
                for (const [id, event] of timers) {
                    if (event.due <= until && event.due < due) {
                        next = id;
                        due = event.due;
                    }
                }
                if (next === undefined)
                    break;
                const event = timers.get(next);
                timers.delete(next);
                now = due;
                event.callback();
            }
            now = until;
        },
        pendingCount: () => timers.size,
    };
}
/** A synthetic peer, never a source of trust. Explicit epoch, version and seq override the defaults. */
export function createLifecycleTestHarness(options) {
    const clock = virtualClock();
    const controller = createShellLifecycleController({ ...options, clock });
    const peer = options.peer ?? "v2";
    const capabilities = options.capabilities ?? [
        ...new Set(Object.values(EVENT_CAPABILITY)), ...Object.values(STRUCTURED_CAPABILITY),
    ];
    let isMainFrame = options.isMainFrame ?? true;
    const seqByEpoch = new Map();
    const setEpochSeq = (epoch, value) => {
        seqByEpoch.delete(epoch);
        if (seqByEpoch.size >= 16)
            seqByEpoch.delete(seqByEpoch.keys().next().value);
        seqByEpoch.set(epoch, value);
    };
    function connect() {
        if (peer === "none")
            return false;
        const currentEpoch = controller.getState().epoch;
        const accepted = controller.acceptBridge({
            platform: "ios", version: 1, epoch: currentEpoch,
            supportedVersions: peer === "v1" ? [1] : [1, 2], capabilities, postMessage() { },
        });
        if (accepted)
            setEpochSeq(currentEpoch, 0);
        return accepted;
    }
    connect();
    function send(message, frameInfo) {
        const { version, epoch, url } = controller.getState();
        const lastSeq = seqByEpoch.get(epoch) ?? 0;
        const sample = { version, epoch, seq: lastSeq + 1, ...message };
        const accepted = controller.handleIncomingMessage(sample, frameInfo ?? { isMainFrame, sourceOrigin: new URL(url).origin });
        if (accepted && isSequence(sample.seq))
            setEpochSeq(epoch, Math.max(lastSeq, sample.seq));
        return accepted;
    }
    function recover() {
        const item = controller.beginRecovery();
        if (!item || !controller.markReady(item.transitionId, item.epoch) ||
            !controller.commitTransition(item.transitionId, item.epoch))
            return false;
        connect();
        return true;
    }
    function interruptRecovery(tab) {
        const item = controller.beginRecovery();
        if (!item || !controller.switchTab(tab))
            return false;
        connect();
        return !controller.markReady(item.transitionId, item.epoch) && !controller.commitTransition(item.transitionId, item.epoch);
    }
    return {
        controller, clock, connect, send, setMainFrame(main) { isMainFrame = main; },
        terminate: controller.handleWebContentTermination, recover, interruptRecovery, focus: controller.setFocus,
    };
}
/** Deterministic replay. `recover` begins a provisional recovery; `ready` and `commit` promote it. */
export function replayShellEvents(config, events) {
    const harness = createLifecycleTestHarness(config);
    const c = harness.controller;
    for (const event of events) {
        switch (event.type) {
            case "begin":
                c.beginTransition(event.tab, event.url);
                break;
            case "switch":
                c.switchTab(event.tab);
                break;
            case "back":
                c.beginBackGesture();
                break;
            case "ready":
            case "commit":
            case "cancel":
            case "commitBack":
            case "cancelBack": {
                const pending = c.getState().pending;
                const id = event.transitionId ?? pending?.transitionId ?? -1;
                const epoch = event.epoch ?? pending?.epoch ?? "";
                if (event.type === "ready")
                    c.markReady(id, epoch);
                else if (event.type === "commit")
                    c.commitTransition(id, epoch);
                else if (event.type === "cancel")
                    c.cancelTransition(id, epoch);
                else if (event.type === "commitBack")
                    c.commitBackGesture(id, epoch);
                else
                    c.cancelBackGesture(id, epoch);
                break;
            }
            case "draft":
                c.saveDraft(event.tab, event.draft, event.meta);
                break;
            case "terminate":
                harness.terminate();
                break;
            case "recover":
                c.beginRecovery();
                break;
            case "connect":
                harness.connect();
                break;
            case "fallback":
                c.fallback();
                break;
            case "message":
                harness.send(event.message, event.frameInfo);
                break;
            case "advance":
                harness.clock.advance(event.ms);
                break;
            case "lifecycle":
                c.setAppLifecycle(event.state);
                break;
            case "viewport":
                c.setViewport(event.viewport);
                break;
            case "keyboard":
                c.setKeyboardInset(event.inset);
                break;
            case "focus":
                c.setFocus(event.id, event.start, event.end);
                break;
            case "deepLink":
                c.routeDeepLink(event.url);
                break;
            case "popup":
                c.handlePopup(event.url);
                break;
            case "sheet":
                c.openSheet(event.id, event.detents);
                break;
            case "dismissSheet":
                c.dismissSheet();
                break;
            case "dispose":
                c.dispose();
                break;
        }
    }
    const finalState = c.getState();
    return {
        finalState, ...c.getMetrics(), activeObserverCount: c.getActiveObserverCount(), activeViewCount: c.getActiveViewCount(),
        chromeTakeoverConfirmed: finalState.chromeTakeoverConfirmed,
    };
}

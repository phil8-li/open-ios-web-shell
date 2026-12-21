export type BridgeProtocolVersion = 1 | 2

export const SUPPORTED_PROTOCOL_VERSIONS = [1, 2] as const

export type IOSBridge<V extends BridgeProtocolVersion = 1> = {
  platform: "ios"
  version: V
  supportedVersions?: readonly number[]
  epoch: string
  capabilities: readonly string[]
  postMessage: (message: Record<string, unknown>) => void
}

export type ReadBridgeOptions = {
  /** Accepted protocol versions. Defaults to `[1]` for backward compatibility. */
  supportedVersions?: readonly BridgeProtocolVersion[]
  /** Required bridge capabilities. Defaults to `["navigation"]`. */
  requiredCapabilities?: readonly string[]
}

export type NegotiatedBridge = {
  bridge: IOSBridge<BridgeProtocolVersion>
  version: BridgeProtocolVersion
  capabilities: readonly string[]
}

export type CurrentMessageOptions = {
  /** Accepted protocol version(s). Defaults to `1` for backward compatibility. */
  version?: BridgeProtocolVersion | readonly BridgeProtocolVersion[]
}

export type OriginValidationOptions = {
  /** Allow loopback HTTP origins (`localhost`, `127.0.0.1`, `[::1]`). Debug-only; defaults to `false`. */
  allowLoopback?: boolean
}

export type ThemeColorScheme = "system" | "light" | "dark"

export type NavigationEvent<T extends string> =
  | { type: "navigate"; tab: T; seq?: number }
  | { type: "navigated"; tab: T; seq?: number }
  | { type: "menu"; seq?: number }
  | { type: "action"; revision: number; id: string; seq?: number }
  | { type: "lifecycle"; state: "active" | "inactive" | "background"; seq?: number }
  | { type: "insets"; top: number; right: number; bottom: number; left: number; seq?: number }
  | {
      type: "theme"
      colorScheme: ThemeColorScheme
      accentHex?: string
      backgroundHex?: string
      tokens?: Record<string, string>
      seq?: number
    }

export const EVENT_CAPABILITY = {
  navigate: "navigation",
  navigated: "navigation",
  menu: "menu",
  action: "action",
  lifecycle: "lifecycle",
  insets: "insets",
  theme: "theme",
} as const satisfies Record<NavigationEvent<string>["type"], string>

export type HapticStyle = "light" | "medium" | "heavy" | "selection" | "success" | "warning" | "error"
export type SheetDetent = "medium" | "large"
export type NativeRequest =
  | { type: "haptic"; style: HapticStyle; seq: number }
  | { type: "sheet"; id: string; detents: readonly SheetDetent[]; seq: number }

export type ViewportEvent = {
  type: "viewport"
  width: number
  height: number
  top: number
  right: number
  bottom: number
  left: number
  keyboard: number
  seq: number
}

export type BridgeEvent<T extends string> = NavigationEvent<T> | NativeRequest | ViewportEvent
export const STRUCTURED_CAPABILITY = { haptic: "haptics", sheet: "sheet", viewport: "viewport" } as const

export type BridgeDiagnostics = {
  accepted: number
  droppedStaleEpoch: number
  droppedStaleSeq: number
  droppedMissingCap: number
  droppedUnknownTab: number
  coalescedInsets: number
}

export type BatchOptions = { coalesceInsets?: boolean }

export type ReadNavigationEventOptions = {
  /** When supplied, rejects any event whose required capability is absent. */
  capabilities?: readonly string[]
  /** Accepted protocol version(s). Defaults to `1` for backward compatibility. */
  version?: BridgeProtocolVersion | readonly BridgeProtocolVersion[]
}

export type NavigationEventReaderOptions = ReadNavigationEventOptions & {
  /** When `true`, rejects events that omit a monotonic `seq` number. Defaults to `false`. */
  requireSeq?: boolean
  /** Opt in to a Set snapshot for a fixed capability list. Mutable policies remain live by default. */
  snapshotCapabilities?: boolean
}

type Reader<E> = {
  (value: unknown): E | null
  read: (value: unknown) => E | null
  reset: (nextEpoch: string, nextOptions?: NavigationEventReaderOptions) => void
  getEpoch: () => string
  getLastSeq: () => number | null
}

// Keep the original structural type usable by existing reader implementations.
export type NavigationEventReader<T extends string> = Reader<NavigationEvent<T>>
export type BatchReader<E> = Reader<E> & {
  readBatch: (values: Iterable<unknown>, options?: BatchOptions) => E[]
  stats: () => BridgeDiagnostics
}

export type HandshakeState = "pending" | "connected" | "fallback"

export type HandshakeFallbackReason =
  | "timeout"
  | "missing-bridge"
  | "unsupported-version"
  | "aborted"

export type HandshakeResult =
  | {
      mode: "native"
      bridge: IOSBridge<BridgeProtocolVersion>
      version: BridgeProtocolVersion
      epoch: string
      capabilities: readonly string[]
    }
  | {
      mode: "web"
      reason: HandshakeFallbackReason
    }

export type HandshakeControllerOptions = {
  /** Milliseconds to wait before falling back to plain web navigation. Defaults to `1500`. */
  timeoutMs?: number
  /** Protocol versions this web client supports. Defaults to `[1, 2]`. */
  supportedVersions?: readonly BridgeProtocolVersion[]
  /** Required capabilities for native mode. Defaults to `["navigation"]`. */
  requiredCapabilities?: readonly string[]
  /** Optional abort signal to cancel a pending handshake. */
  signal?: AbortSignal
  /** Invoked when the handshake falls back to plain web mode. */
  onFallback?: (reason: HandshakeFallbackReason) => void
}

export type WaitForBridgeHandshakeOptions = HandshakeControllerOptions & {
  /** Poll interval in milliseconds when given a getter function. Defaults to `25`. */
  pollIntervalMs?: number
}

export type HandshakeController = {
  readonly promise: Promise<HandshakeResult>
  start: (initialBridge?: unknown) => Promise<HandshakeResult>
  acceptBridge: (candidate: unknown) => boolean
  acknowledgeNavigation: (tab: string, seq?: number) => boolean
  fallback: (reason?: HandshakeFallbackReason) => void
  dispose: () => void
  getState: () => HandshakeState
  getResult: () => HandshakeResult | null
}

const KNOWN_VERSIONS = new Set<number>(SUPPORTED_PROTOCOL_VERSIONS)
const LOOPBACK_HOSTS = new Set(["localhost", "127.0.0.1", "::1", "[::1]"])
const HEX_COLOR_RE = /^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$/

function isKnownVersion(value: unknown): value is BridgeProtocolVersion {
  return typeof value === "number" && Number.isInteger(value) && KNOWN_VERSIONS.has(value)
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value)
}

/** Negotiates the highest mutually supported protocol version between peer and local versions. */
export function negotiateProtocolVersion(
  peer:
    | number
    | readonly number[]
    | { version?: unknown; supportedVersions?: unknown },
  local: readonly BridgeProtocolVersion[] = SUPPORTED_PROTOCOL_VERSIONS,
): BridgeProtocolVersion | null {
  const localSet = new Set<BridgeProtocolVersion>(local.filter(isKnownVersion))
  if (localSet.size === 0) return null

  let peerVersions: number[] = []
  if (typeof peer === "number") {
    if (!Number.isInteger(peer)) return null
    peerVersions = [peer]
  } else if (Array.isArray(peer)) {
    if (peer.length === 0 || !peer.every((v) => typeof v === "number" && Number.isInteger(v))) {
      return null
    }
    peerVersions = [...peer]
  } else if (isPlainObject(peer)) {
    if (peer.supportedVersions !== undefined) {
      if (
        !Array.isArray(peer.supportedVersions) ||
        peer.supportedVersions.length === 0 ||
        !peer.supportedVersions.every((v) => typeof v === "number" && Number.isInteger(v))
      ) {
        return null
      }
      if (peer.version !== undefined && (typeof peer.version !== "number" || !Number.isInteger(peer.version))) {
        return null
      }
      peerVersions = [...peer.supportedVersions]
    } else if (typeof peer.version === "number" && Number.isInteger(peer.version)) {
      peerVersions = [peer.version]
    } else {
      return null
    }
  } else {
    return null
  }

  let best: BridgeProtocolVersion | null = null
  for (const version of peerVersions) {
    if (isKnownVersion(version) && localSet.has(version)) {
      if (best === null || version > best) best = version
    }
  }
  return best
}

/** A host supplies the bridge object only for a trusted document. */
export function readIOSBridge(value: unknown): IOSBridge | null
export function readIOSBridge(
  value: unknown,
  options: ReadBridgeOptions,
): IOSBridge<BridgeProtocolVersion> | null
export function readIOSBridge(
  value: unknown,
  options?: ReadBridgeOptions,
): IOSBridge<BridgeProtocolVersion> | null {
  if (!isPlainObject(value)) return null
  const bridge = value as Partial<IOSBridge<BridgeProtocolVersion>>
  if (bridge.platform !== "ios") return null
  if (typeof bridge.epoch !== "string" || bridge.epoch.length === 0) return null
  if (
    !Array.isArray(bridge.capabilities) ||
    !bridge.capabilities.every((key) => typeof key === "string" && key.length > 0)
  ) {
    return null
  }
  const required = options?.requiredCapabilities ?? ["navigation"]
  if (!required.every((cap) => bridge.capabilities!.includes(cap))) return null
  if (typeof bridge.postMessage !== "function") return null

  if (!options?.supportedVersions) {
    return bridge.version === 1 ? (bridge as IOSBridge) : null
  }
  if (typeof bridge.version !== "number" || !Number.isInteger(bridge.version)) return null
  const negotiated = negotiateProtocolVersion(
    { version: bridge.version, supportedVersions: bridge.supportedVersions },
    options.supportedVersions,
  )
  return negotiated !== null ? (bridge as IOSBridge<BridgeProtocolVersion>) : null
}

/** Validates an injected bridge and negotiates the highest common protocol version (v1/v2). */
export function negotiateIOSBridge(
  value: unknown,
  options?: ReadBridgeOptions,
): NegotiatedBridge | null {
  const supportedVersions = options?.supportedVersions ?? SUPPORTED_PROTOCOL_VERSIONS
  const bridge = readIOSBridge(value, { ...options, supportedVersions })
  if (!bridge) return null
  const version = negotiateProtocolVersion(
    { version: bridge.version, supportedVersions: bridge.supportedVersions },
    supportedVersions,
  )
  if (version === null) return null
  return {
    bridge,
    version,
    capabilities: [...bridge.capabilities],
  }
}

export function currentMessage(
  value: unknown,
  epoch: string,
  options?: CurrentMessageOptions,
): Record<string, unknown> | null {
  if (!epoch || !isPlainObject(value)) return null
  const message = value
  if (message.epoch !== epoch) return null
  const allowed = options?.version ?? 1
  if (Array.isArray(allowed)) {
    return isKnownVersion(message.version) && allowed.includes(message.version) ? message : null
  }
  return message.version === allowed ? message : null
}

/** Builds a type guard accepting only the configured non-empty destination IDs. */
export function createTabGuard<const T extends readonly string[]>(
  ids: T,
): (tab: unknown) => tab is T[number] {
  const allowed = new Set<string>()
  for (const id of ids) {
    if (typeof id === "string" && id.length > 0) allowed.add(id)
  }
  return (tab: unknown): tab is T[number] => typeof tab === "string" && allowed.has(tab)
}

function hasRawAuthorityCredentials(raw: string): boolean {
  const schemeSep = raw.indexOf("://")
  if (schemeSep === -1) return false
  const rest = raw.slice(schemeSep + 3)
  let end = rest.length
  for (const sep of ["/", "?", "#", "\\"]) {
    const idx = rest.indexOf(sep)
    if (idx !== -1 && idx < end) end = idx
  }
  return rest.slice(0, end).includes("@")
}

type ParsedCanonicalOrigin = {
  scheme: "https" | "http"
  host: string
  port: number
}

function parseCanonicalTrustedOrigin(
  raw: string,
  options?: OriginValidationOptions,
): ParsedCanonicalOrigin | null {
  if (typeof raw !== "string" || raw.length === 0) return null
  if (hasRawAuthorityCredentials(raw)) return null
  let parsed: URL
  try {
    parsed = new URL(raw)
  } catch {
    return null
  }
  const scheme = parsed.protocol.slice(0, -1).toLowerCase()
  if (scheme !== "https" && scheme !== "http") return null
  if (parsed.username !== "" || parsed.password !== "") return null
  if (parsed.search !== "" || parsed.hash !== "" || parsed.pathname !== "/") return null

  const rawHost = parsed.hostname.toLowerCase()
  if (!rawHost) return null
  if (rawHost.startsWith(".") || rawHost.endsWith(".") || rawHost.includes("..")) return null
  if (!/^[a-z0-9.[\]:-]+$/.test(rawHost)) return null

  const loopback = LOOPBACK_HOSTS.has(rawHost)
  const allowLoopback = options?.allowLoopback === true
  if (scheme === "https") {
    if (loopback) return null
    if (!/^[a-z0-9.-]+$/.test(rawHost)) return null
    const labels = rawHost.split(".")
    const tld = labels[labels.length - 1]
    if (labels.length < 2 || !tld || !/^[a-z]/.test(tld)) return null
  } else if (!(allowLoopback && loopback)) {
    return null
  }

  const defaultPort = scheme === "https" ? 443 : 80
  const port = parsed.port === "" ? defaultPort : Number(parsed.port)
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null

  const authorityHost =
    rawHost.includes(":") && !rawHost.startsWith("[") ? `[${rawHost}]` : rawHost
  const canonical = `${scheme}://${authorityHost}${port === defaultPort ? "" : `:${port}`}`
  if (raw !== canonical) return null

  return { scheme, host: authorityHost, port }
}

/**
 * TypeScript parity helper for Swift `ShellConfig.permits(_:)` / `WebOrigin.trusts(_:)`.
 * Validates that `trustedOrigin` is canonical and checks that `url` matches its scheme,
 * host, and effective port (matching explicit `:443` / `:80` default ports) with no credentials.
 * Note: JavaScript checks are advisory only and never establish native trust.
 */
export function isValidOrigin(
  url: unknown,
  trustedOrigin: string,
  options?: OriginValidationOptions,
): boolean {
  // One bounded cache entry; never retain arbitrary candidate URLs or invalid origins.
  const loopback = options?.allowLoopback === true
  if (lastOrigin && lastOrigin.raw === trustedOrigin && lastOrigin.loopback === loopback) {
    return matchesOrigin(url, trustedOrigin, lastOrigin.parsed)
  }
  const parsed = parseCanonicalTrustedOrigin(trustedOrigin, { allowLoopback: loopback })
  if (!parsed) return false
  lastOrigin = { raw: trustedOrigin, parsed, loopback }
  return matchesOrigin(url, trustedOrigin, parsed)
}

let lastOrigin: { raw: string; parsed: ParsedCanonicalOrigin; loopback: boolean } | undefined
const INVALID_URL_SPACE = /[\r\n\t]/

/** Compile a trusted origin once. Invalid configuration fails closed. */
export function createOriginMatcher(trustedOrigin: string, options?: OriginValidationOptions) {
  const parsed = parseCanonicalTrustedOrigin(trustedOrigin, options)
  return (url: unknown): boolean => parsed !== null && matchesOrigin(url, trustedOrigin, parsed)
}

function matchesOrigin(url: unknown, raw: string, trusted: ParsedCanonicalOrigin): boolean {
  if (typeof url !== "string" && !(url instanceof URL)) return false
  if (typeof url === "string") {
    if (url === raw) return true
    if (!url || url !== url.trim() || INVALID_URL_SPACE.test(url)) return false
    // Only bypass WHATWG parsing at an exact authority boundary. Other spellings,
    // default ports, mixed case and credentials take the full validation path.
    const boundary = url.charCodeAt(raw.length)
    if ((boundary === 47 || boundary === 63 || boundary === 35) && url.startsWith(raw)) return true
    if (hasRawAuthorityCredentials(url)) return false
  }
  let parsed: URL
  try {
    parsed = url instanceof URL ? url : new URL(url)
  } catch {
    return false
  }
  if (parsed.username !== "" || parsed.password !== "") return false
  const scheme = parsed.protocol.slice(0, -1).toLowerCase()
  if (scheme !== trusted.scheme) return false
  const rawHost = parsed.hostname.toLowerCase()
  const host = rawHost.includes(":") && !rawHost.startsWith("[") ? `[${rawHost}]` : rawHost
  if (host !== trusted.host) return false
  const defaultPort = scheme === "https" ? 443 : 80
  const effectivePort = parsed.port === "" ? defaultPort : Number(parsed.port)
  return effectivePort === trusted.port
}

function isSequence(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0
}

function isInset(value: unknown): value is number {
  return typeof value === "number" && value >= 0 && value <= 1000
}

function isDimension(value: unknown): value is number {
  return typeof value === "number" && value >= 0 && value <= 16384
}

function isHapticStyle(value: unknown): value is HapticStyle {
  return value === "light" || value === "medium" || value === "heavy" || value === "selection"
    || value === "success" || value === "warning" || value === "error"
}

function isDetent(value: unknown): value is SheetDetent {
  return value === "medium" || value === "large"
}

function parseRequest(event: Record<string, unknown>, type: unknown, seq: number): NativeRequest | null {
  if (type === "haptic") {
    const style = event.style
    return isHapticStyle(style) ? { type: "haptic", style, seq } : null
  }
  const { id, detents } = event
  if (type !== "sheet" || typeof id !== "string" || !id || id.length > 256 ||
      !Array.isArray(detents) || detents.length < 1 || detents.length > 2) return null
  const first = detents[0]
  const second = detents[1]
  if (!isDetent(first)) return null
  if (detents.length === 1) return { type: "sheet", id, detents: [first], seq }
  if (!isDetent(second) || second === first) return null
  return { type: "sheet", id, detents: [first, second], seq }
}

/** Send only whitelisted fields after v2 negotiation. Native decides whether to act. */
export function postNativeRequest(result: HandshakeResult, request: NativeRequest): boolean {
  if (result.mode !== "native" || result.version !== 2 || !isPlainObject(request)) return false
  const seq = request.seq
  if (!isSequence(seq)) return false
  const parsed = parseRequest(request, request.type, seq)
  if (!parsed || !result.capabilities.includes(STRUCTURED_CAPABILITY[parsed.type])) return false
  try {
    result.bridge.postMessage({ version: 2, epoch: result.epoch, ...parsed })
    return true
  } catch {
    return false
  }
}

/** Apply validated viewport metrics to a host-owned element's style, without accessing the DOM. */
export function syncViewportCSS(style: Pick<CSSStyleDeclaration, "setProperty">, event: ViewportEvent): boolean {
  if (!isDimension(event.width) || !isDimension(event.height) || !isDimension(event.keyboard) ||
      !isInset(event.top) || !isInset(event.right) || !isInset(event.bottom) || !isInset(event.left)) return false
  for (const key of ["width", "height", "top", "right", "bottom", "left", "keyboard"] as const) {
    style.setProperty(`--webshell-${key}`, `${event[key]}px`)
  }
  return true
}

function parseOptionalTokens(value: unknown): { ok: true; tokens?: Record<string, string> } | { ok: false } {
  if (value === undefined) return { ok: true }
  if (!isPlainObject(value)) return { ok: false }
  const entries = Object.entries(value)
  if (entries.length > 64) return { ok: false }
  const result: Record<string, string> = {}
  for (const [key, val] of entries) {
    if (
      key.length === 0 ||
      key.length > 64 ||
      key === "__proto__" ||
      key === "constructor" ||
      key === "prototype" ||
      typeof val !== "string" ||
      val.length > 256
    ) {
      return { ok: false }
    }
    result[key] = val
  }
  return { ok: true, tokens: result }
}

export function readNavigationEvent<T extends string>(
  value: unknown,
  epoch: string,
  acceptsTab: (tab: unknown) => tab is T,
  options?: ReadNavigationEventOptions,
): NavigationEvent<T> | null {
  return parseEvent(value, epoch, acceptsTab, options, options?.capabilities, false) as NavigationEvent<T> | null
}

function parseEvent<T extends string>(
  value: unknown,
  epoch: string,
  acceptsTab: (tab: unknown) => tab is T,
  options: ReadNavigationEventOptions | undefined,
  caps: Set<string> | readonly string[] | undefined,
  structured: boolean,
  stats?: BridgeDiagnostics,
): BridgeEvent<T> | null {
  const event = currentMessage(value, epoch, options)
  if (!event) {
    if (stats && isPlainObject(value)) {
      const incoming = value.epoch
      if (typeof incoming === "string" && incoming !== epoch) stats.droppedStaleEpoch++
    }
    return null
  }
  const { seq, type } = event
  if (seq !== undefined && !isSequence(seq)) return null
  let required: string
  let needsExplicitGrant = false
  if (type === "insets" || type === "action") {
    required = type
  } else if (type === "viewport" || type === "haptic" || type === "sheet") {
    if (!structured || event.version !== 2 || seq === undefined) return null
    needsExplicitGrant = true
    required = STRUCTURED_CAPABILITY[type]
  } else {
    if (typeof type !== "string") return null
    required = EVENT_CAPABILITY[type as keyof typeof EVENT_CAPABILITY]
    if (typeof required !== "string") return null
  }
  const permitted = caps instanceof Set ? caps.has(required) : caps?.includes(required) ?? !needsExplicitGrant
  if (!permitted) {
    if (stats) stats.droppedMissingCap++
    return null
  }

  if (type === "insets" || type === "viewport") {
    const { top, right, bottom, left } = event
    if (!isInset(top) || !isInset(right) || !isInset(bottom) || !isInset(left)) return null
    if (type === "viewport") {
      const { width, height, keyboard } = event
      if (!isDimension(width) || !isDimension(height) || !isDimension(keyboard) || seq === undefined) return null
      return { type, top, right, bottom, left, width, height, keyboard, seq }
    }
    return seq === undefined ? { type, top, right, bottom, left } : { type, top, right, bottom, left, seq }
  }
  if (type === "action") {
    const { revision, id } = event
    if (!isSequence(revision) || typeof id !== "string" || !id || id.length > 256) return null
    return seq === undefined ? { type, revision, id } : { type, revision, id, seq }
  }
  if (type === "navigate" || type === "navigated") {
    const tab = event.tab
    if (!acceptsTab(tab)) {
      if (stats) stats.droppedUnknownTab++
      return null
    }
    return seq === undefined ? { type, tab } : { type, tab, seq }
  }
  if (type === "menu") return seq === undefined ? { type } : { type, seq }
  if (type === "lifecycle") {
    const state = event.state
    if (state !== "active" && state !== "inactive" && state !== "background") return null
    return seq === undefined ? { type, state } : { type, state, seq }
  }
  if ((type === "haptic" || type === "sheet") && seq !== undefined) return parseRequest(event, type, seq)

  if (type === "theme") {
    if (
      event.colorScheme !== "system" &&
      event.colorScheme !== "light" &&
      event.colorScheme !== "dark"
    ) {
      return null
    }
    if (
      event.accentHex !== undefined &&
      (typeof event.accentHex !== "string" || !HEX_COLOR_RE.test(event.accentHex))
    ) {
      return null
    }
    if (
      event.backgroundHex !== undefined &&
      (typeof event.backgroundHex !== "string" || !HEX_COLOR_RE.test(event.backgroundHex))
    ) {
      return null
    }
    const parsedTokens = parseOptionalTokens(event.tokens)
    if (!parsedTokens.ok) return null
    const themeEvent: Extract<NavigationEvent<T>, { type: "theme" }> = {
      type: "theme",
      colorScheme: event.colorScheme,
    }
    if (event.accentHex !== undefined) themeEvent.accentHex = event.accentHex
    if (event.backgroundHex !== undefined) themeEvent.backgroundHex = event.backgroundHex
    if (parsedTokens.tokens !== undefined) themeEvent.tokens = parsedTokens.tokens
    if (seq !== undefined) themeEvent.seq = seq
    return themeEvent
  }

  return null
}

/**
 * Stateful event reader that enforces document epoch, optional capabilities, and strict
 * monotonic sequence numbers (`seq`), dropping stale, reordered, or duplicate messages.
 */
export function createNavigationEventReader<T extends string>(
  epoch: string,
  acceptsTab: (tab: unknown) => tab is T,
  options: NavigationEventReaderOptions & { structured: boolean },
): BatchReader<BridgeEvent<T>>
export function createNavigationEventReader<T extends string>(
  epoch: string,
  acceptsTab: (tab: unknown) => tab is T,
  options?: NavigationEventReaderOptions,
): BatchReader<NavigationEvent<T>>
export function createNavigationEventReader<T extends string>(
  epoch: string,
  acceptsTab: (tab: unknown) => tab is T,
  options?: NavigationEventReaderOptions & { structured?: boolean },
): BatchReader<BridgeEvent<T>> {
  const structured = options?.structured === true
  let activeOptions: NavigationEventReaderOptions | undefined = options
  const snapshot = (policy?: NavigationEventReaderOptions) =>
    policy?.snapshotCapabilities && policy.capabilities ? new Set(policy.capabilities) : undefined
  let caps = snapshot(options)
  let generation = 0
  let lastSeq: number | null = null
  const stats: BridgeDiagnostics = {
    accepted: 0, droppedStaleEpoch: 0, droppedStaleSeq: 0,
    droppedMissingCap: 0, droppedUnknownTab: 0, coalescedInsets: 0,
  }
  const read = (value: unknown): BridgeEvent<T> | null => {
    const started = generation
    const parsed = parseEvent(value, epoch, acceptsTab, activeOptions,
      caps ?? activeOptions?.capabilities, structured, stats)
    if (!parsed) return null
    const requireSeq = activeOptions?.requireSeq
    // User-defined properties and tab guards can reenter the reader. Commit only
    // after validation, against the current generation and current watermark.
    if (started !== generation) {
      stats.droppedStaleEpoch++
      return null
    }
    if (parsed.seq === undefined) {
      if (requireSeq) return null
    } else {
      if (lastSeq !== null && parsed.seq <= lastSeq) {
        stats.droppedStaleSeq++
        return null
      }
      lastSeq = parsed.seq
    }
    stats.accepted++
    return parsed
  }
  const reset = (nextEpoch: string, nextOptions?: NavigationEventReaderOptions): void => {
    generation++
    epoch = nextEpoch
    if (nextOptions !== undefined) {
      activeOptions = nextOptions
      caps = snapshot(nextOptions)
    }
    lastSeq = null
  }
  const readBatch = (values: Iterable<unknown>, batch?: BatchOptions): BridgeEvent<T>[] => {
    const result: BridgeEvent<T>[] = []
    const started = generation
    const coalesce = batch?.coalesceInsets === true
    for (const value of values) {
      if (generation !== started) break
      const parsed = read(value)
      const previous = coalesce ? result[result.length - 1] : undefined
      if (!parsed) continue
      if (parsed.type === "insets" && previous?.type === "insets") {
        result[result.length - 1] = parsed
        stats.coalescedInsets++
      } else {
        result.push(parsed)
      }
    }
    return generation === started ? result : []
  }
  return Object.assign(read, {
    read, reset, readBatch, getEpoch: () => epoch, getLastSeq: () => lastSeq, stats: () => ({ ...stats }),
  })
}

/** Reuse the same reader across bursts so stale/duplicate sequences never cross a batch boundary. */
export function readNavigationBatch<E>(
  values: Iterable<unknown>, reader: BatchReader<E>, options?: BatchOptions,
): E[] {
  return reader.readBatch(values, options)
}

/**
 * Manages the web-side bridge handshake with timeout-based fallback to plain web navigation
 * and navigation acknowledgement (`"navigated"`) dispatch.
 */
export function createHandshakeController(
  options?: HandshakeControllerOptions,
): HandshakeController {
  const timeoutMs =
    typeof options?.timeoutMs === "number" &&
    Number.isFinite(options.timeoutMs) &&
    options.timeoutMs >= 0
      ? options.timeoutMs
      : 1500
  const supportedVersions = options?.supportedVersions ?? SUPPORTED_PROTOCOL_VERSIONS
  const requiredCapabilities = options?.requiredCapabilities ?? ["navigation"]

  let state: HandshakeState = "pending"
  let disposed = false
  let result: HandshakeResult | null = null
  let timer: ReturnType<typeof setTimeout> | null = null
  let resolvePromise!: (value: HandshakeResult) => void

  const promise = new Promise<HandshakeResult>((resolve) => {
    resolvePromise = resolve
  })

  const clearTimer = (): void => {
    if (timer !== null) {
      clearTimeout(timer)
      timer = null
    }
  }

  const onAbort = (): void => {
    fallback("aborted")
  }

  const cleanupSignal = (): void => {
    options?.signal?.removeEventListener("abort", onAbort)
  }

  const fallback = (reason: HandshakeFallbackReason = "timeout"): void => {
    if (state !== "pending") return
    clearTimer()
    cleanupSignal()
    state = "fallback"
    result = { mode: "web", reason }
    resolvePromise(result)
    try {
      options?.onFallback?.(reason)
    } catch {
      // Keep fallback termination deterministic even if the caller's callback throws.
    }
  }

  const acceptBridge = (candidate: unknown): boolean => {
    if (disposed || state !== "pending") return false
    if (options?.signal?.aborted) {
      fallback("aborted")
      return false
    }
    const negotiated = negotiateIOSBridge(candidate, {
      supportedVersions,
      requiredCapabilities,
    })
    if (!negotiated) return false
    try {
      negotiated.bridge.postMessage({
        version: negotiated.version,
        epoch: negotiated.bridge.epoch,
        type: "handshake",
        supportedVersions: [...supportedVersions],
      })
    } catch {
      return false
    }
    clearTimer()
    cleanupSignal()
    state = "connected"
    result = {
      mode: "native",
      bridge: negotiated.bridge,
      version: negotiated.version,
      epoch: negotiated.bridge.epoch,
      capabilities: negotiated.capabilities,
    }
    resolvePromise(result)
    return true
  }

  const start = (initialBridge?: unknown): Promise<HandshakeResult> => {
    if (disposed || state !== "pending") return promise
    if (options?.signal?.aborted) {
      fallback("aborted")
      return promise
    }
    if (initialBridge !== undefined) {
      if (acceptBridge(initialBridge)) return promise
      if (state !== "pending") return promise
      if (
        isPlainObject(initialBridge) &&
        initialBridge.platform === "ios" &&
        typeof initialBridge.version === "number" &&
        negotiateProtocolVersion(
          {
            version: initialBridge.version,
            supportedVersions: initialBridge.supportedVersions,
          },
          supportedVersions,
        ) === null
      ) {
        fallback("unsupported-version")
        return promise
      }
    }
    if (timeoutMs === 0) {
      fallback("timeout")
      return promise
    }
    options?.signal?.addEventListener("abort", onAbort, { once: true })
    if (timer === null) {
      timer = setTimeout(() => {
        fallback("timeout")
      }, timeoutMs)
    }
    return promise
  }

  const acknowledgeNavigation = (tab: string, seq?: number): boolean => {
    if (disposed || state !== "connected" || result?.mode !== "native") return false
    if (typeof tab !== "string" || tab.length === 0) return false
    if (seq !== undefined && !isSequence(seq)) return false
    const message: Record<string, unknown> = {
      version: result.version,
      epoch: result.epoch,
      type: "navigated",
      tab,
    }
    if (seq !== undefined) message.seq = seq
    try {
      result.bridge.postMessage(message)
      return true
    } catch {
      return false
    }
  }

  const dispose = (): void => {
    if (disposed) return
    disposed = true
    if (state === "pending") {
      fallback("aborted")
    } else {
      clearTimer()
      cleanupSignal()
    }
  }

  return {
    promise,
    start,
    acceptBridge,
    acknowledgeNavigation,
    fallback,
    dispose,
    getState: () => state,
    getResult: () => result,
  }
}

/**
 * Waits for a valid iOS bridge (direct value or async getter) and falls back to plain web mode
 * if the handshake times out, is aborted, or advertises no mutually supported protocol version.
 */
export function waitForBridgeHandshake(
  source: unknown | (() => unknown),
  options?: WaitForBridgeHandshakeOptions,
): Promise<HandshakeResult> {
  const controller = createHandshakeController(options)
  if (options?.signal?.aborted) {
    controller.fallback("aborted")
    return controller.promise
  }
  if (typeof source !== "function") {
    const promise = controller.start(source)
    if (controller.getState() === "pending") {
      controller.fallback("missing-bridge")
    }
    return promise
  }

  const getter = source as () => unknown
  const pollIntervalMs =
    typeof options?.pollIntervalMs === "number" &&
    Number.isFinite(options.pollIntervalMs) &&
    options.pollIntervalMs > 0
      ? options.pollIntervalMs
      : 25

  const readCandidate = (): unknown => {
    if (options?.signal?.aborted) {
      controller.fallback("aborted")
      return undefined
    }
    try {
      return getter()
    } catch {
      return undefined
    }
  }

  const initial = readCandidate()
  if (controller.getState() !== "pending") return controller.promise
  if (initial !== undefined && initial !== null) {
    if (controller.acceptBridge(initial)) return controller.promise
  }

  const promise = controller.start()
  if (controller.getState() !== "pending") return promise

  const pollTimer = setInterval(() => {
    if (controller.getState() !== "pending") {
      clearInterval(pollTimer)
      return
    }
    const candidate = readCandidate()
    if (controller.getState() !== "pending") {
      clearInterval(pollTimer)
      return
    }
    if (candidate !== undefined && candidate !== null && controller.acceptBridge(candidate)) {
      clearInterval(pollTimer)
    }
  }, pollIntervalMs)

  return promise.finally(() => {
    clearInterval(pollTimer)
  })
}

export type WarmTabState = { draft: string; scrollX?: number; scrollY?: number }
export type WarmTabSnapshot = [string, WarmTabState][]

/** In-memory only. The app chooses whether and where to persist a snapshot. */
export function createWarmTabStateStore({ maxTabs = 5, maxEntryBytes = 65536 } = {}) {
  if (!Number.isSafeInteger(maxTabs) || maxTabs <= 0 ||
      !Number.isSafeInteger(maxEntryBytes) || maxEntryBytes <= 0) {
    throw new RangeError("Warm tab limits must be positive safe integers")
  }
  const encoder = new TextEncoder()
  const entries = new Map<string, WarmTabState>()
  const set = (tab: string, state: WarmTabState): boolean => {
    if (typeof tab !== "string" || !tab || tab.length > maxEntryBytes || !isPlainObject(state)) return false
    const { draft, scrollX, scrollY } = state
    if (typeof draft !== "string" || draft.length > maxEntryBytes - tab.length ||
        (scrollX !== undefined && !Number.isFinite(scrollX)) ||
        (scrollY !== undefined && !Number.isFinite(scrollY))) return false
    const copy: WarmTabState = { draft }
    if (scrollX !== undefined) copy.scrollX = scrollX
    if (scrollY !== undefined) copy.scrollY = scrollY
    if (encoder.encode(JSON.stringify([tab, copy])).length > maxEntryBytes) return false
    entries.delete(tab)
    if (entries.size >= maxTabs) entries.delete(entries.keys().next().value!)
    entries.set(tab, copy)
    return true
  }
  return {
    set,
    get(tab: string): WarmTabState | undefined {
      const state = entries.get(tab)
      if (!state) return undefined
      entries.delete(tab)
      entries.set(tab, state)
      return { ...state }
    },
    get size() { return entries.size },
    delete: (tab: string) => entries.delete(tab),
    clear: () => entries.clear(),
    snapshot: (): WarmTabSnapshot => Array.from(entries, ([tab, state]) => [tab, { ...state }]),
    restore(snapshot: unknown): number {
      if (!Array.isArray(snapshot)) return 0
      entries.clear()
      for (let i = Math.max(0, snapshot.length - maxTabs); i < snapshot.length; i++) {
        const pair = snapshot[i]
        if (Array.isArray(pair) && pair.length === 2) set(pair[0], pair[1])
      }
      return entries.size
    },
  }
}

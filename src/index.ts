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

export type ReadNavigationEventOptions = {
  /** When supplied, rejects any event whose required capability is absent. */
  capabilities?: readonly string[]
  /** Accepted protocol version(s). Defaults to `1` for backward compatibility. */
  version?: BridgeProtocolVersion | readonly BridgeProtocolVersion[]
}

export type NavigationEventReaderOptions = ReadNavigationEventOptions & {
  /** When `true`, rejects events that omit a monotonic `seq` number. Defaults to `false`. */
  requireSeq?: boolean
}

export type NavigationEventReader<T extends string> = {
  (value: unknown): NavigationEvent<T> | null
  read: (value: unknown) => NavigationEvent<T> | null
  reset: (nextEpoch: string, nextOptions?: NavigationEventReaderOptions) => void
  getEpoch: () => string
  getLastSeq: () => number | null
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
  const trusted = parseCanonicalTrustedOrigin(trustedOrigin, options)
  if (!trusted) return false
  if (typeof url !== "string" && !(url instanceof URL)) return false
  if (typeof url === "string") {
    if (
      url.length === 0 ||
      url !== url.trim() ||
      /[\r\n\t]/.test(url) ||
      hasRawAuthorityCredentials(url)
    ) {
      return false
    }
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

function readOptionalSeq(value: unknown): { ok: true; seq?: number } | { ok: false } {
  if (value === undefined) return { ok: true }
  if (typeof value === "number" && Number.isSafeInteger(value) && value >= 0) {
    return { ok: true, seq: value }
  }
  return { ok: false }
}

function withOptionalSeq<E extends Record<string, unknown>>(
  event: E,
  seq: number | undefined,
): E & { seq?: number } {
  return seq === undefined ? event : { ...event, seq }
}

function hasRequiredCapability(
  type: NavigationEvent<string>["type"],
  capabilities: readonly string[] | undefined,
): boolean {
  if (capabilities === undefined) return true
  const required = EVENT_CAPABILITY[type]
  return capabilities.includes(required)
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
  const event = currentMessage(value, epoch, { version: options?.version })
  if (!event) return null
  const parsedSeq = readOptionalSeq(event.seq)
  if (!parsedSeq.ok) return null
  const seq = parsedSeq.seq

  if (event.type === "navigate") {
    if (!hasRequiredCapability("navigate", options?.capabilities)) return null
    if (!acceptsTab(event.tab)) return null
    return withOptionalSeq({ type: "navigate" as const, tab: event.tab }, seq)
  }

  if (event.type === "navigated") {
    if (!hasRequiredCapability("navigated", options?.capabilities)) return null
    if (!acceptsTab(event.tab)) return null
    return withOptionalSeq({ type: "navigated" as const, tab: event.tab }, seq)
  }

  if (event.type === "menu") {
    if (!hasRequiredCapability("menu", options?.capabilities)) return null
    return withOptionalSeq({ type: "menu" as const }, seq)
  }

  if (event.type === "action") {
    if (!hasRequiredCapability("action", options?.capabilities)) return null
    if (
      typeof event.revision === "number" &&
      Number.isSafeInteger(event.revision) &&
      event.revision >= 0 &&
      typeof event.id === "string" &&
      event.id.length > 0 &&
      event.id.length <= 256
    ) {
      return withOptionalSeq(
        { type: "action" as const, revision: event.revision, id: event.id },
        seq,
      )
    }
    return null
  }

  if (event.type === "lifecycle") {
    if (!hasRequiredCapability("lifecycle", options?.capabilities)) return null
    if (
      event.state === "active" ||
      event.state === "inactive" ||
      event.state === "background"
    ) {
      const state: "active" | "inactive" | "background" = event.state
      return withOptionalSeq({ type: "lifecycle" as const, state }, seq)
    }
    return null
  }

  if (event.type === "insets") {
    if (!hasRequiredCapability("insets", options?.capabilities)) return null
    const values = [event.top, event.right, event.bottom, event.left]
    if (
      values.every(
        (n) => typeof n === "number" && Number.isFinite(n) && n >= 0 && n <= 1000,
      )
    ) {
      return withOptionalSeq(
        {
          type: "insets" as const,
          top: event.top as number,
          right: event.right as number,
          bottom: event.bottom as number,
          left: event.left as number,
        },
        seq,
      )
    }
    return null
  }

  if (event.type === "theme") {
    if (!hasRequiredCapability("theme", options?.capabilities)) return null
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
    return withOptionalSeq(themeEvent, seq)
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
  options?: NavigationEventReaderOptions,
): NavigationEventReader<T> {
  let activeEpoch = epoch
  let activeOptions: NavigationEventReaderOptions | undefined = options
  let lastSeq: number | null = null

  const read = (value: unknown): NavigationEvent<T> | null => {
    const parsed = readNavigationEvent(value, activeEpoch, acceptsTab, activeOptions)
    if (!parsed) return null
    if (activeOptions?.requireSeq && parsed.seq === undefined) return null
    if (parsed.seq !== undefined) {
      if (lastSeq !== null && parsed.seq <= lastSeq) return null
      lastSeq = parsed.seq
    }
    return parsed
  }

  const reset = (nextEpoch: string, nextOptions?: NavigationEventReaderOptions): void => {
    activeEpoch = nextEpoch
    if (nextOptions !== undefined) activeOptions = nextOptions
    lastSeq = null
  }

  const getEpoch = (): string => activeEpoch
  const getLastSeq = (): number | null => lastSeq

  return Object.assign(read, { read, reset, getEpoch, getLastSeq })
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
    const parsedSeq = readOptionalSeq(seq)
    if (!parsedSeq.ok) return false
    const message: Record<string, unknown> = {
      version: result.version,
      epoch: result.epoch,
      type: "navigated",
      tab,
    }
    if (parsedSeq.seq !== undefined) message.seq = parsedSeq.seq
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

export type BridgeProtocolVersion = 1 | 2;
export declare const SUPPORTED_PROTOCOL_VERSIONS: readonly [1, 2];
export type IOSBridge<V extends BridgeProtocolVersion = 1> = {
    platform: "ios";
    version: V;
    supportedVersions?: readonly number[];
    epoch: string;
    capabilities: readonly string[];
    postMessage: (message: Record<string, unknown>) => void;
};
export type ReadBridgeOptions = {
    /** Accepted protocol versions. Defaults to `[1]` for backward compatibility. */
    supportedVersions?: readonly BridgeProtocolVersion[];
    /** Required bridge capabilities. Defaults to `["navigation"]`. */
    requiredCapabilities?: readonly string[];
};
export type NegotiatedBridge = {
    bridge: IOSBridge<BridgeProtocolVersion>;
    version: BridgeProtocolVersion;
    capabilities: readonly string[];
};
export type CurrentMessageOptions = {
    /** Accepted protocol version(s). Defaults to `1` for backward compatibility. */
    version?: BridgeProtocolVersion | readonly BridgeProtocolVersion[];
};
export type OriginValidationOptions = {
    /** Allow loopback HTTP origins (`localhost`, `127.0.0.1`, `[::1]`). Debug-only; defaults to `false`. */
    allowLoopback?: boolean;
};
export type ThemeColorScheme = "system" | "light" | "dark";
export type NavigationEvent<T extends string> = {
    type: "navigate";
    tab: T;
    seq?: number;
} | {
    type: "navigated";
    tab: T;
    seq?: number;
} | {
    type: "menu";
    seq?: number;
} | {
    type: "action";
    revision: number;
    id: string;
    seq?: number;
} | {
    type: "lifecycle";
    state: "active" | "inactive" | "background";
    seq?: number;
} | {
    type: "insets";
    top: number;
    right: number;
    bottom: number;
    left: number;
    seq?: number;
} | {
    type: "theme";
    colorScheme: ThemeColorScheme;
    accentHex?: string;
    backgroundHex?: string;
    tokens?: Record<string, string>;
    seq?: number;
};
export declare const EVENT_CAPABILITY: {
    readonly navigate: "navigation";
    readonly navigated: "navigation";
    readonly menu: "menu";
    readonly action: "action";
    readonly lifecycle: "lifecycle";
    readonly insets: "insets";
    readonly theme: "theme";
};
export type ReadNavigationEventOptions = {
    /** When supplied, rejects any event whose required capability is absent. */
    capabilities?: readonly string[];
    /** Accepted protocol version(s). Defaults to `1` for backward compatibility. */
    version?: BridgeProtocolVersion | readonly BridgeProtocolVersion[];
};
export type NavigationEventReaderOptions = ReadNavigationEventOptions & {
    /** When `true`, rejects events that omit a monotonic `seq` number. Defaults to `false`. */
    requireSeq?: boolean;
};
export type NavigationEventReader<T extends string> = {
    (value: unknown): NavigationEvent<T> | null;
    read: (value: unknown) => NavigationEvent<T> | null;
    reset: (nextEpoch: string, nextOptions?: NavigationEventReaderOptions) => void;
    getEpoch: () => string;
    getLastSeq: () => number | null;
};
export type HandshakeState = "pending" | "connected" | "fallback";
export type HandshakeFallbackReason = "timeout" | "missing-bridge" | "unsupported-version" | "aborted";
export type HandshakeResult = {
    mode: "native";
    bridge: IOSBridge<BridgeProtocolVersion>;
    version: BridgeProtocolVersion;
    epoch: string;
    capabilities: readonly string[];
} | {
    mode: "web";
    reason: HandshakeFallbackReason;
};
export type HandshakeControllerOptions = {
    /** Milliseconds to wait before falling back to plain web navigation. Defaults to `1500`. */
    timeoutMs?: number;
    /** Protocol versions this web client supports. Defaults to `[1, 2]`. */
    supportedVersions?: readonly BridgeProtocolVersion[];
    /** Required capabilities for native mode. Defaults to `["navigation"]`. */
    requiredCapabilities?: readonly string[];
    /** Optional abort signal to cancel a pending handshake. */
    signal?: AbortSignal;
    /** Invoked when the handshake falls back to plain web mode. */
    onFallback?: (reason: HandshakeFallbackReason) => void;
};
export type WaitForBridgeHandshakeOptions = HandshakeControllerOptions & {
    /** Poll interval in milliseconds when given a getter function. Defaults to `25`. */
    pollIntervalMs?: number;
};
export type HandshakeController = {
    readonly promise: Promise<HandshakeResult>;
    start: (initialBridge?: unknown) => Promise<HandshakeResult>;
    acceptBridge: (candidate: unknown) => boolean;
    acknowledgeNavigation: (tab: string, seq?: number) => boolean;
    fallback: (reason?: HandshakeFallbackReason) => void;
    dispose: () => void;
    getState: () => HandshakeState;
    getResult: () => HandshakeResult | null;
};
/** Negotiates the highest mutually supported protocol version between peer and local versions. */
export declare function negotiateProtocolVersion(peer: number | readonly number[] | {
    version?: unknown;
    supportedVersions?: unknown;
}, local?: readonly BridgeProtocolVersion[]): BridgeProtocolVersion | null;
/** A host supplies the bridge object only for a trusted document. */
export declare function readIOSBridge(value: unknown): IOSBridge | null;
export declare function readIOSBridge(value: unknown, options: ReadBridgeOptions): IOSBridge<BridgeProtocolVersion> | null;
/** Validates an injected bridge and negotiates the highest common protocol version (v1/v2). */
export declare function negotiateIOSBridge(value: unknown, options?: ReadBridgeOptions): NegotiatedBridge | null;
export declare function currentMessage(value: unknown, epoch: string, options?: CurrentMessageOptions): Record<string, unknown> | null;
/** Builds a type guard accepting only the configured non-empty destination IDs. */
export declare function createTabGuard<const T extends readonly string[]>(ids: T): (tab: unknown) => tab is T[number];
/**
 * TypeScript parity helper for Swift `ShellConfig.permits(_:)` / `WebOrigin.trusts(_:)`.
 * Validates that `trustedOrigin` is canonical and checks that `url` matches its scheme,
 * host, and effective port (matching explicit `:443` / `:80` default ports) with no credentials.
 * Note: JavaScript checks are advisory only and never establish native trust.
 */
export declare function isValidOrigin(url: unknown, trustedOrigin: string, options?: OriginValidationOptions): boolean;
export declare function readNavigationEvent<T extends string>(value: unknown, epoch: string, acceptsTab: (tab: unknown) => tab is T, options?: ReadNavigationEventOptions): NavigationEvent<T> | null;
/**
 * Stateful event reader that enforces document epoch, optional capabilities, and strict
 * monotonic sequence numbers (`seq`), dropping stale, reordered, or duplicate messages.
 */
export declare function createNavigationEventReader<T extends string>(epoch: string, acceptsTab: (tab: unknown) => tab is T, options?: NavigationEventReaderOptions): NavigationEventReader<T>;
/**
 * Manages the web-side bridge handshake with timeout-based fallback to plain web navigation
 * and navigation acknowledgement (`"navigated"`) dispatch.
 */
export declare function createHandshakeController(options?: HandshakeControllerOptions): HandshakeController;
/**
 * Waits for a valid iOS bridge (direct value or async getter) and falls back to plain web mode
 * if the handshake times out, is aborted, or advertises no mutually supported protocol version.
 */
export declare function waitForBridgeHandshake(source: unknown | (() => unknown), options?: WaitForBridgeHandshakeOptions): Promise<HandshakeResult>;

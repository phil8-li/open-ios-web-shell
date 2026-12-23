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
export type HapticStyle = "light" | "medium" | "heavy" | "selection" | "success" | "warning" | "error";
export type SheetDetent = "medium" | "large";
export type NativeRequest = {
    type: "haptic";
    style: HapticStyle;
    seq: number;
} | {
    type: "sheet";
    id: string;
    detents: readonly SheetDetent[];
    seq: number;
};
export type ViewportEvent = {
    type: "viewport";
    width: number;
    height: number;
    top: number;
    right: number;
    bottom: number;
    left: number;
    keyboard: number;
    seq: number;
};
export type ChromeEvent = {
    type: "chrome";
    status: "confirmed" | "released";
    seq: number;
};
export type BridgeEvent<T extends string> = NavigationEvent<T> | NativeRequest | ViewportEvent | ChromeEvent;
export declare const STRUCTURED_CAPABILITY: {
    readonly haptic: "haptics";
    readonly sheet: "sheet";
    readonly viewport: "viewport";
    readonly chrome: "chrome";
};
export type BridgeDiagnostics = {
    accepted: number;
    droppedStaleEpoch: number;
    droppedStaleSeq: number;
    droppedMissingCap: number;
    droppedUnknownTab: number;
    coalescedInsets: number;
};
export type BatchOptions = {
    coalesceInsets?: boolean;
    coalesceViewport?: boolean;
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
    /** Opt in to a Set snapshot for a fixed capability list. Mutable policies remain live by default. */
    snapshotCapabilities?: boolean;
};
type Reader<E> = {
    (value: unknown): E | null;
    read: (value: unknown) => E | null;
    reset: (nextEpoch: string, nextOptions?: NavigationEventReaderOptions) => void;
    getEpoch: () => string;
    getLastSeq: () => number | null;
};
export type NavigationEventReader<T extends string> = Reader<NavigationEvent<T>>;
export type BatchReader<E> = Reader<E> & {
    readBatch: (values: Iterable<unknown>, options?: BatchOptions) => E[];
    stats: () => BridgeDiagnostics;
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
/** Compile a trusted origin once. Invalid configuration fails closed. */
export declare function createOriginMatcher(trustedOrigin: string, options?: OriginValidationOptions): (url: unknown) => boolean;
/** Send only whitelisted fields after v2 negotiation. Native decides whether to act. */
export declare function postNativeRequest(result: HandshakeResult, request: NativeRequest): boolean;
/** Apply validated viewport metrics to a host-owned element's style, without accessing the DOM. */
export declare function syncViewportCSS(style: Pick<CSSStyleDeclaration, "setProperty">, event: ViewportEvent): boolean;
export declare function readNavigationEvent<T extends string>(value: unknown, epoch: string, acceptsTab: (tab: unknown) => tab is T, options?: ReadNavigationEventOptions): NavigationEvent<T> | null;
/**
 * Stateful event reader that enforces document epoch, optional capabilities, and strict
 * monotonic sequence numbers (`seq`), dropping stale, reordered, or duplicate messages.
 * Protocol versions are normalized at creation and reset. Call `reader.reset(epoch, options)`
 * when renegotiating a version; unlike versions, capabilities remain live unless snapshotted.
 */
export declare function createNavigationEventReader<T extends string>(epoch: string, acceptsTab: (tab: unknown) => tab is T, options: NavigationEventReaderOptions & {
    structured: boolean;
}): BatchReader<BridgeEvent<T>>;
export declare function createNavigationEventReader<T extends string>(epoch: string, acceptsTab: (tab: unknown) => tab is T, options?: NavigationEventReaderOptions): BatchReader<NavigationEvent<T>>;
/** Reuse the same reader across bursts so stale/duplicate sequences never cross a batch boundary. */
export declare function readNavigationBatch<E>(values: Iterable<unknown>, reader: BatchReader<E>, options?: BatchOptions): E[];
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
export type WarmTabState = {
    draft: string;
    scrollX?: number;
    scrollY?: number;
};
export type WarmTabSnapshot = [string, WarmTabState][];
export type WarmTabByteAccounting = "json-entry" | "utf8-draft";
export type WarmTabStoreOptions = {
    maxTabs?: number | undefined;
    maxEntryBytes?: number | undefined;
    byteAccounting?: WarmTabByteAccounting | undefined;
};
export type WarmTabSaveFailureReason = "invalid-tab" | "invalid-state" | "oversize" | "unknown-destination" | "disposed";
export type WarmTabSaveResult = {
    ok: boolean;
    reason: WarmTabSaveFailureReason | null;
    bytes: number;
    maxEntryBytes: number;
    evictedKey: string | null;
    preservedPrevious: boolean;
};
/** In-memory only. The app chooses whether and where to persist a snapshot. */
export declare function createWarmTabStateStore({ maxTabs, maxEntryBytes, byteAccounting, }?: WarmTabStoreOptions): {
    set: (tab: string, state: WarmTabState) => boolean;
    setDetailed: (tab: string, state: WarmTabState) => WarmTabSaveResult;
    get(tab: string): WarmTabState | undefined;
    peek(tab: string): WarmTabState | undefined;
    readonly size: number;
    delete: (tab: string) => boolean;
    clear: () => void;
    snapshot: () => WarmTabSnapshot;
    restore(snapshot: unknown): number;
};
export type ShellDestination = {
    id: string;
    path: string;
    title?: string;
};
export type ShellOriginOptions = OriginValidationOptions & {
    allowedOrigins?: readonly string[];
};
/** Pick the most specific route on a segment boundary; a configured root is the fallback. */
export declare function resolveDeepLink(url: string, trustedOrigin: string, destinations: readonly ShellDestination[], options?: ShellOriginOptions): {
    destinationId: string;
    path: string;
    search: string;
    hash: string;
    url: string;
} | null;
export declare function isSameDocumentNavigation(from: string | null | undefined, to: string, options?: {
    isReload?: boolean;
    hasActiveSession?: boolean;
    isBackForward?: boolean;
}): boolean;
export type PopupIntent = {
    action: "same-origin";
    url: string;
} | {
    action: "blocked";
    reason: "invalid-url" | "untrusted-origin";
};
export declare function classifyPopupIntent(url: string, trustedOrigin: string, options?: ShellOriginOptions): PopupIntent;
/** Fail closed even if a caller supplies an untrusted start URL. */
export declare function resolveRetryUrl(currentUrl: string | null | undefined, lastCommittedUrl: string | null | undefined, startUrl: string, trustedOrigin: string, options?: ShellOriginOptions): string | null;
export type LifecycleClock = {
    now(): number;
    setTimeout(callback: () => void, ms: number): number;
    clearTimeout(id: number): void;
};
export type ShellConfig = ShellOriginOptions & {
    origin: string;
    mode: "shared" | "per-tab";
    destinations: readonly ShellDestination[];
    /** Pass the trusted host's initial document identifier; never read it from an incoming message. */
    epoch?: string;
    clock?: LifecycleClock;
    supportedVersions?: readonly BridgeProtocolVersion[];
    timeoutMs?: number;
};
export type ShellFrameInfo = {
    isMainFrame: boolean;
    sourceOrigin: string;
    tab?: string | undefined;
};
export type ShellViewport = Omit<ViewportEvent, "type" | "seq">;
export type ShellLifecycle = "active" | "inactive" | "background";
export type ShellMemoryState = "healthy" | "recoverable-process" | "unrecoverable-memory";
export type ShellMemoryReason = "active" | "process-terminated" | "load-failed" | "clean-view-evicted" | "unsaved-webcontent-lost" | "draft-capacity-rejected" | "draft-capacity-evicted" | "shell-disposed" | "unknown-destination";
export type ShellRecoveryState = {
    tab: string;
    memoryState: ShellMemoryState;
    reason: ShellMemoryReason;
    canRecoverUrl: boolean;
    recoveryUrl: string | null;
    hasInMemoryDraft: boolean;
};
export type ShellTransition = {
    transitionId: number;
    epoch: string;
    tab: string;
    url: string;
    kind: "navigate" | "back" | "recovery";
};
export type ShellState = {
    activeTab: string;
    epoch: string;
    url: string;
    pending: ShellTransition | null;
    lifecycle: ShellLifecycle;
    terminated: boolean;
    disposed: boolean;
    handshake: HandshakeState;
    version: BridgeProtocolVersion | null;
    chromeTakeoverConfirmed: boolean;
    viewport: ShellViewport;
    effectiveBottom: number;
    insets: {
        top: number;
        right: number;
        bottom: number;
        left: number;
    };
    sheet: {
        id: string;
        detents: readonly SheetDetent[];
    } | null;
    focus: string | null;
    selection: [number, number] | null;
    backDepth: number;
};
/**
 * Host-side model, not an authority for WebKit frame identity. Only hand it trusted
 * frame metadata. Attach a fresh bridge with acceptBridge() after each document commit.
 * Times are cumulative: begin → ready is page content; ready → commit is native promotion.
 */
export declare function createShellLifecycleController(config: ShellConfig): {
    getState: () => ShellState;
    getMetrics: () => {
        rejectedUnknownTab: number;
        duplicateCommits: number;
        staleEpochAccepts: number;
        rejectedNonMainFrame: number;
        rejectedOrigin: number;
        rejectedStaleEpoch: number;
        rejectedCommits: number;
        restoredDrafts: number;
        nativeTransitionMs: number;
        pageContentMs: number;
        transitionsProcessed: number;
    };
    getHistory: () => {
        transitionId: number;
        epoch: string;
        tab: string;
        url: string;
        kind: "navigate" | "back" | "recovery";
        outcome: "committed" | "cancelled";
    }[];
    subscribe(listener: (state: ShellState) => void): () => void;
    getActiveObserverCount: () => number;
    getActiveViewCount: () => number;
    acceptBridge: (candidate: unknown) => boolean;
    shouldHideWebControls: () => boolean;
    fallback: () => void;
    invalidate: () => void;
    handleIncomingMessage: (message: unknown, frame?: ShellFrameInfo) => boolean;
    beginTransition: (tab: string, target?: string) => ShellTransition | null;
    markReady: (id: number, document: string) => boolean;
    commitTransition: (id: number, document: string) => boolean;
    cancelTransition: (id: number, document: string) => boolean;
    switchTab: (tab: string) => boolean;
    beginBackGesture: () => ShellTransition | null;
    commitBackGesture: (id: number, document: string) => boolean;
    cancelBackGesture: (id: number, document: string) => boolean;
    handleWebContentTermination: () => void;
    beginRecovery: () => ShellTransition | null;
    setAppLifecycle: (state: ShellLifecycle) => boolean;
    setViewport: ({ width, height, top, right, bottom, left, keyboard }: ShellViewport) => boolean;
    setKeyboardInset: (keyboard: number) => boolean;
    setFocus: (id: string | null, start?: number, end?: number) => boolean;
    routeDeepLink: (target: string) => boolean;
    handlePopup: (target: string) => boolean;
    openSheet: (id: string, detents: readonly SheetDetent[]) => boolean;
    dismissSheet: () => boolean;
    saveDraft: (tab: string, draft: string, meta?: Omit<WarmTabState, "draft">) => boolean;
    saveDraftDetailed: (tab: string, draft: string, meta?: Omit<WarmTabState, "draft">) => WarmTabSaveResult;
    getDraft: (tab: string) => WarmTabState | undefined;
    clearDraft: (tab: string) => void;
    getRecoveryState: (tab?: string) => ShellRecoveryState;
    evictCleanInactive: (keeping?: number) => string[];
    dispose: () => void;
};
export type ShellLifecycleController = ReturnType<typeof createShellLifecycleController>;
export type LifecycleTestOptions = Omit<ShellConfig, "clock"> & {
    peer?: "v2" | "v1" | "none";
    capabilities?: readonly string[];
    isMainFrame?: boolean;
};
/** A synthetic peer, never a source of trust. Explicit epoch, version and seq override the defaults. */
export declare function createLifecycleTestHarness(options: LifecycleTestOptions): {
    controller: {
        getState: () => ShellState;
        getMetrics: () => {
            rejectedUnknownTab: number;
            duplicateCommits: number;
            staleEpochAccepts: number;
            rejectedNonMainFrame: number;
            rejectedOrigin: number;
            rejectedStaleEpoch: number;
            rejectedCommits: number;
            restoredDrafts: number;
            nativeTransitionMs: number;
            pageContentMs: number;
            transitionsProcessed: number;
        };
        getHistory: () => {
            transitionId: number;
            epoch: string;
            tab: string;
            url: string;
            kind: "navigate" | "back" | "recovery";
            outcome: "committed" | "cancelled";
        }[];
        subscribe(listener: (state: ShellState) => void): () => void;
        getActiveObserverCount: () => number;
        getActiveViewCount: () => number;
        acceptBridge: (candidate: unknown) => boolean;
        shouldHideWebControls: () => boolean;
        fallback: () => void;
        invalidate: () => void;
        handleIncomingMessage: (message: unknown, frame?: ShellFrameInfo) => boolean;
        beginTransition: (tab: string, target?: string) => ShellTransition | null;
        markReady: (id: number, document: string) => boolean;
        commitTransition: (id: number, document: string) => boolean;
        cancelTransition: (id: number, document: string) => boolean;
        switchTab: (tab: string) => boolean;
        beginBackGesture: () => ShellTransition | null;
        commitBackGesture: (id: number, document: string) => boolean;
        cancelBackGesture: (id: number, document: string) => boolean;
        handleWebContentTermination: () => void;
        beginRecovery: () => ShellTransition | null;
        setAppLifecycle: (state: ShellLifecycle) => boolean;
        setViewport: ({ width, height, top, right, bottom, left, keyboard }: ShellViewport) => boolean;
        setKeyboardInset: (keyboard: number) => boolean;
        setFocus: (id: string | null, start?: number, end?: number) => boolean;
        routeDeepLink: (target: string) => boolean;
        handlePopup: (target: string) => boolean;
        openSheet: (id: string, detents: readonly SheetDetent[]) => boolean;
        dismissSheet: () => boolean;
        saveDraft: (tab: string, draft: string, meta?: Omit<WarmTabState, "draft">) => boolean;
        saveDraftDetailed: (tab: string, draft: string, meta?: Omit<WarmTabState, "draft">) => WarmTabSaveResult;
        getDraft: (tab: string) => WarmTabState | undefined;
        clearDraft: (tab: string) => void;
        getRecoveryState: (tab?: string) => ShellRecoveryState;
        evictCleanInactive: (keeping?: number) => string[];
        dispose: () => void;
    };
    clock: {
        now: () => number;
        setTimeout(callback: () => void, ms: number): number;
        clearTimeout(id: number): void;
        advance(ms: number): void;
        pendingCount: () => number;
    };
    connect: () => boolean;
    send: (message: Record<string, unknown>, frameInfo?: ShellFrameInfo) => boolean;
    setMainFrame(main: boolean): void;
    terminate: () => void;
    recover: () => boolean;
    interruptRecovery: (tab: string) => boolean;
    focus: (id: string | null, start?: number, end?: number) => boolean;
};
export type ShellReplayEvent = {
    type: "switch";
    tab: string;
} | {
    type: "begin";
    tab: string;
    url?: string;
} | {
    type: "ready" | "commit" | "cancel" | "commitBack" | "cancelBack";
    transitionId?: number;
    epoch?: string;
} | {
    type: "draft";
    tab: string;
    draft: string;
    meta?: Omit<WarmTabState, "draft">;
} | {
    type: "terminate" | "recover" | "connect" | "fallback" | "back" | "dispose" | "dismissSheet";
} | {
    type: "message";
    message: Record<string, unknown>;
    frameInfo?: ShellFrameInfo;
} | {
    type: "advance";
    ms: number;
} | {
    type: "lifecycle";
    state: ShellLifecycle;
} | {
    type: "viewport";
    viewport: ShellViewport;
} | {
    type: "keyboard";
    inset: number;
} | {
    type: "focus";
    id: string | null;
    start?: number;
    end?: number;
} | {
    type: "deepLink" | "popup";
    url: string;
} | {
    type: "sheet";
    id: string;
    detents: readonly SheetDetent[];
};
/** Deterministic replay. `recover` begins a provisional recovery; `ready` and `commit` promote it. */
export declare function replayShellEvents(config: LifecycleTestOptions, events: readonly ShellReplayEvent[]): {
    activeObserverCount: number;
    activeViewCount: number;
    chromeTakeoverConfirmed: boolean;
    rejectedUnknownTab: number;
    duplicateCommits: number;
    staleEpochAccepts: number;
    rejectedNonMainFrame: number;
    rejectedOrigin: number;
    rejectedStaleEpoch: number;
    rejectedCommits: number;
    restoredDrafts: number;
    nativeTransitionMs: number;
    pageContentMs: number;
    transitionsProcessed: number;
    finalState: ShellState;
};
export {};

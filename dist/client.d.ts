import { type BridgeEvent } from "./index.js";
/** "connecting": no answer yet. "web": work as a plain web page. A late answer from the app still changes "web" to "native". */
export type ShellMode = "connecting" | "native" | "web";
export type ShellErrorCode = "stale-document" | "not-connected" | "unsupported" | "invalid" | "too-large" | "busy" | "inactive" | "cancelled" | "timeout" | "failed" | "closed" | "no-shell" | "left-page";
/** What the app told this document when it connected. */
export type ShellInfo = {
    readonly methods: readonly string[];
    readonly lifecycle: "active" | "inactive" | "background";
    readonly visible: boolean;
    readonly limits: {
        readonly messageBytes: number;
        readonly draftBytes: number;
        readonly concurrentRequests: number;
    };
};
/** The app refused a message that has no reply of its own. `ref` is the `seq` of that message. */
export type RejectedMessage = {
    readonly of: string;
    readonly reason: string;
    readonly ref?: number;
};
export type ShellClientOptions<T extends string = string> = {
    /** Tabs that `onNavigate` accepts. Needed for a shared web view. */
    tabs?: readonly T[];
    /** Show the tab, then resolve. The client then answers the app, so the answer cannot be forgotten or sent early. */
    onNavigate?: (tab: T) => void | Promise<void>;
    onEvent?: (event: BridgeEvent<T>) => void;
    onMode?: (mode: ShellMode) => void;
    onRejected?: (message: RejectedMessage) => void;
    /** How long the page waits before it works without the app. Default 1500. */
    timeoutMs?: number;
    /** Default 30000. */
    requestTimeoutMs?: number;
    /** For tests. Default: `() => globalThis.__webShellBridge` and `globalThis`. */
    bridge?: () => unknown;
    target?: Pick<EventTarget, "addEventListener" | "removeEventListener">;
};
export type RequestOptions = {
    signal?: AbortSignal;
    timeoutMs?: number;
};
export type ShellClient = {
    /** Resolves once, with the first answer or after `timeoutMs`. It never rejects. */
    readonly ready: Promise<Exclude<ShellMode, "connecting">>;
    readonly mode: ShellMode;
    readonly info: ShellInfo | null;
    /** Calls a method of the app. Rejects with `ShellRequestError`. The library never repeats a request on its own. */
    request<R = unknown>(method: string, params?: Record<string, unknown>, options?: RequestOptions): Promise<R>;
    draft(key?: string, options?: DraftOptions): DraftEditor;
    dispose(): void;
};
export type StoredDraft = {
    readonly text: string;
    readonly revision: number;
    readonly savedAt: string;
    /** "disk": it survives the end of the app. "memory": only the end of the page. */
    readonly stored: "memory" | "disk";
};
/**
 * "memory": the app holds this exact text, and it survives the end of the page. "disk": it also survives the end of the app.
 * "unsaved": no app, or an app without drafts. "conflict" and "refused": the stored text did not change; see `detail`.
 */
export type DraftStatus = "idle" | "waiting" | "saving" | "memory" | "disk" | "unsaved" | "conflict" | "refused" | "failed";
export type DraftOptions = {
    /** The tab that owns the draft in a shared web view. Default: the tab on screen. */
    tab?: string;
    /** Set this only if the user can type nowhere else on this page. The app may then release the page to free memory. */
    coversPage?: boolean;
    /** Wait after the last change. Default 250. The client saves at once when the page is hidden or left. */
    delayMs?: number;
    onStatus?: (status: DraftStatus, detail: DraftDetail) => void;
};
export type DraftDetail = {
    readonly revision: number;
    /** After "conflict": the stored draft, or null if it was removed. */
    readonly current?: StoredDraft | null;
    /** After "refused": which limit, and how far over it. Sizes are UTF-8 bytes. */
    readonly limit?: "entry-bytes" | "total-bytes" | "entries";
    readonly size?: number;
    readonly max?: number;
    readonly error?: ShellErrorCode;
};
export type DraftEditor = {
    readonly key: string;
    readonly status: DraftStatus;
    /** The stored draft, or null. Show it and let the user decide. Never send it by itself. */
    load(): Promise<StoredDraft | null>;
    /** Remembers the newest text and saves it after `delayMs`. One save is in flight at a time. */
    update(text: string): void;
    /** Saves now. Resolves with the final status of the newest text. It never rejects. */
    flush(): Promise<DraftStatus>;
    /** After "conflict": replace the stored draft with this text. */
    overwrite(text: string): Promise<DraftStatus>;
    /** Call this after the text was really sent. A late save cannot bring the draft back. */
    clear(): Promise<void>;
};
export type TextMetrics = {
    /** What the draft limit counts. */
    readonly utf8Bytes: number;
    /** `string.length` in JavaScript. */
    readonly utf16Units: number;
    readonly codePoints: number;
    /** What a reader calls a character. */
    readonly graphemes: number;
};
export declare class ShellRequestError extends Error {
    readonly code: ShellErrorCode;
    constructor(code: ShellErrorCode, message: string);
}
export declare function textMetrics(text: string): TextMetrics;
export declare function createShellClient<T extends string = string>(options?: ShellClientOptions<T>): ShellClient;

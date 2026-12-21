export type IOSBridge = {
    platform: "ios";
    version: 1;
    epoch: string;
    capabilities: readonly string[];
    postMessage: (message: Record<string, unknown>) => void;
};
/** A host supplies the bridge object only for a trusted document. */
export declare function readIOSBridge(value: unknown): IOSBridge | null;
export declare function currentMessage(value: unknown, epoch: string): Record<string, unknown> | null;
export type NavigationEvent<T extends string> = {
    type: "navigate";
    tab: T;
} | {
    type: "menu";
} | {
    type: "action";
    revision: number;
    id: string;
} | {
    type: "lifecycle";
    state: "active" | "inactive" | "background";
} | {
    type: "insets";
    top: number;
    right: number;
    bottom: number;
    left: number;
};
export declare function readNavigationEvent<T extends string>(value: unknown, epoch: string, acceptsTab: (tab: unknown) => tab is T): NavigationEvent<T> | null;

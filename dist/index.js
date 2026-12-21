/** A host supplies the bridge object only for a trusted document. */
export function readIOSBridge(value) {
    if (!value || typeof value !== "object")
        return null;
    const bridge = value;
    return bridge.platform === "ios" &&
        bridge.version === 1 &&
        typeof bridge.epoch === "string" &&
        bridge.epoch.length > 0 &&
        Array.isArray(bridge.capabilities) &&
        bridge.capabilities.includes("navigation") &&
        bridge.capabilities.every((key) => typeof key === "string") &&
        typeof bridge.postMessage === "function"
        ? bridge
        : null;
}
export function currentMessage(value, epoch) {
    if (!epoch || !value || typeof value !== "object" || Array.isArray(value))
        return null;
    const message = value;
    return message.version === 1 && message.epoch === epoch ? message : null;
}
export function readNavigationEvent(value, epoch, acceptsTab) {
    const event = currentMessage(value, epoch);
    if (!event)
        return null;
    if (event.type === "navigate" && acceptsTab(event.tab))
        return { type: "navigate", tab: event.tab };
    if (event.type === "menu")
        return { type: "menu" };
    if (event.type === "action" &&
        Number.isSafeInteger(event.revision) &&
        event.revision >= 0 &&
        typeof event.id === "string" &&
        event.id.length > 0 &&
        event.id.length <= 256) {
        return { type: "action", revision: event.revision, id: event.id };
    }
    if (event.type === "lifecycle" &&
        (event.state === "active" || event.state === "inactive" || event.state === "background"))
        return { type: "lifecycle", state: event.state };
    if (event.type === "insets") {
        const values = [event.top, event.right, event.bottom, event.left];
        if (values.every((n) => typeof n === "number" && Number.isFinite(n) && n >= 0 && n <= 1000)) {
            return {
                type: "insets",
                top: event.top,
                right: event.right,
                bottom: event.bottom,
                left: event.left,
            };
        }
    }
    return null;
}

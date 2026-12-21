export type IOSBridge = {
  platform: "ios"
  version: 1
  epoch: string
  capabilities: readonly string[]
  postMessage: (message: Record<string, unknown>) => void
}

/** A host supplies the bridge object only for a trusted document. */
export function readIOSBridge(value: unknown): IOSBridge | null {
  if (!value || typeof value !== "object") return null
  const bridge = value as Partial<IOSBridge>
  return bridge.platform === "ios" &&
    bridge.version === 1 &&
    typeof bridge.epoch === "string" &&
    bridge.epoch.length > 0 &&
    Array.isArray(bridge.capabilities) &&
    bridge.capabilities.includes("navigation") &&
    bridge.capabilities.every((key) => typeof key === "string") &&
    typeof bridge.postMessage === "function"
    ? (bridge as IOSBridge)
    : null
}

export function currentMessage(value: unknown, epoch: string): Record<string, unknown> | null {
  if (!epoch || !value || typeof value !== "object" || Array.isArray(value)) return null
  const message = value as Record<string, unknown>
  return message.version === 1 && message.epoch === epoch ? message : null
}

export type NavigationEvent<T extends string> =
  | { type: "navigate"; tab: T }
  | { type: "menu" }
  | { type: "action"; revision: number; id: string }
  | { type: "lifecycle"; state: "active" | "inactive" | "background" }
  | { type: "insets"; top: number; right: number; bottom: number; left: number }

export function readNavigationEvent<T extends string>(
  value: unknown,
  epoch: string,
  acceptsTab: (tab: unknown) => tab is T,
): NavigationEvent<T> | null {
  const event = currentMessage(value, epoch)
  if (!event) return null
  if (event.type === "navigate" && acceptsTab(event.tab))
    return { type: "navigate", tab: event.tab }
  if (event.type === "menu") return { type: "menu" }
  if (
    event.type === "action" &&
    Number.isSafeInteger(event.revision) &&
    (event.revision as number) >= 0 &&
    typeof event.id === "string" &&
    event.id.length > 0 &&
    event.id.length <= 256
  ) {
    return { type: "action", revision: event.revision as number, id: event.id }
  }
  if (
    event.type === "lifecycle" &&
    (event.state === "active" || event.state === "inactive" || event.state === "background")
  )
    return { type: "lifecycle", state: event.state }
  if (event.type === "insets") {
    const values = [event.top, event.right, event.bottom, event.left]
    if (values.every((n) => typeof n === "number" && Number.isFinite(n) && n >= 0 && n <= 1000)) {
      return {
        type: "insets",
        top: event.top as number,
        right: event.right as number,
        bottom: event.bottom as number,
        left: event.left as number,
      }
    }
  }
  return null
}

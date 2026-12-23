import Foundation

/// Whether each destination owns a web view, or all of them share one.
public enum ShellMode: String, CaseIterable, Equatable, Sendable {
  case perTab, sharedWebView
}

public enum ShellTransitionKind: String, CaseIterable, Equatable, Sendable {
  case initial, link, back, reload, tabSwitch, deepLink, recovery

  /// Committing one of these also makes its destination the active one.
  var activatesDestination: Bool { self == .tabSwitch || self == .deepLink }
}

/// A document load that has begun but not committed. Callbacks must return both `id` and `epoch`.
public struct ShellTransition: Equatable, Sendable {
  public let id: UInt64
  public let epoch: String
  public let destinationID: String
  public let url: URL
  public let kind: ShellTransitionKind
}

/// What a `markReady`, `commit`, `cancel` or `fail` callback did. Only `.applied` changes state.
public enum ShellCallbackOutcome: String, Equatable, Sendable {
  case applied, duplicate, stale, notReady, untrusted
}

public enum ShellSelectionSource: Equatable, Sendable {
  case native, web
}

public enum ShellSelectionAction: Equatable, Sendable {
  /// Leave the tab as it is, for example while it shows Retry.
  case stay
  /// The right document is already present or loading.
  case show
  /// Begin one load.
  case load(URL, ShellTransitionKind)
  /// Post one `"navigate"` message to the shared document and wait for `"navigated"`.
  case postNavigate(PendingNavigationRequest)
}

public struct ShellSelection: Equatable, Sendable {
  public let destinationID: String
  public let action: ShellSelectionAction
  /// Destinations whose unfinished load was discarded. Stop these web views.
  public let interrupted: [String]
}

public struct ShellDeepLink: Equatable, Sendable {
  public let destinationID: String
  /// `nil` when only the fragment changes, so the current document and session stay.
  public let transition: ShellTransition?
  public let interrupted: [String]
}

public struct ShellBackGesture: Equatable, Sendable {
  public let id: UInt64
  public let destinationID: String
  /// Epoch of the committed document when the gesture began.
  public let epoch: String
}

public enum ShellMessageResult: Equatable, Sendable {
  /// A page that `canCauseVisibleEffects` excludes asked for one. No session state changed.
  case ignored
  case rejected(BridgeRejectionReason)
  case accepted(BridgeDelivery, selection: ShellSelection?)
}

/// A rectangle in points. Avoids a CoreGraphics dependency in the platform-neutral code.
public struct ShellRect: Equatable, Sendable {
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  /// Height of this web view covered by a docked keyboard, in the same coordinate space.
  /// A floating or split keyboard does not reach the bottom edge and counts as zero.
  public func keyboardOverlap(_ keyboard: ShellRect) -> Double {
    let values = [x, y, width, height, keyboard.x, keyboard.y, keyboard.width, keyboard.height]
    guard values.allSatisfy(\.isFinite), width > 0, height > 0,
      keyboard.width > 0, keyboard.height > 0
    else { return 0 }
    let bottom = y + height
    guard keyboard.x < x + width, x < keyboard.x + keyboard.width,
      keyboard.y < bottom, keyboard.y + keyboard.height >= bottom - 1
    else { return 0 }
    return min(height, bottom - keyboard.y)
  }
}

public struct ShellViewport: Equatable, Sendable {
  public let width: Double
  public let height: Double
  public let safeArea: BridgeInsets
  public let keyboard: Double

  public init(width: Double, height: Double, safeArea: BridgeInsets, keyboard: Double) {
    self.width = width
    self.height = height
    self.safeArea = safeArea
    self.keyboard = keyboard
  }

  /// The keyboard covers the bottom safe area, so the two are not added together.
  public var effectiveBottomInset: Double { max(safeArea.bottom, keyboard) }
}

public enum ShellDraftSaveFailure: String, Equatable, Sendable {
  case emptyDestination
  case unknownDestination
  case tornDown
  case oversize
}

public struct ShellDraftSaveResult: Equatable, Sendable {
  public let saved: Bool
  public let failure: ShellDraftSaveFailure?
  public let byteCount: Int
  public let maxEntryBytes: Int
  public let evictedDestinationID: String?
  public let preservedPreviousDraft: Bool

  public init(
    saved: Bool,
    failure: ShellDraftSaveFailure? = nil,
    byteCount: Int,
    maxEntryBytes: Int,
    evictedDestinationID: String? = nil,
    preservedPreviousDraft: Bool = false
  ) {
    self.saved = saved
    self.failure = failure
    self.byteCount = byteCount
    self.maxEntryBytes = maxEntryBytes
    self.evictedDestinationID = evictedDestinationID
    self.preservedPreviousDraft = preservedPreviousDraft
  }
}

/// Distinguishes recoverable WebContent process failures (where the host still owns a
/// permitted recovery URL and optional in-memory draft) from unrecoverable memory states
/// (shell teardown/app eviction, unsaved page-only edits lost on termination, or draft
/// capacity rejection/eviction).
public enum ShellMemoryState: String, Equatable, Sendable {
  case healthy
  case recoverableProcess
  case unrecoverableMemory
}

public enum ShellMemoryReason: String, Equatable, Sendable {
  case active
  case processTerminated
  case loadFailed
  case cleanViewEvicted
  case unsavedWebContentLost
  case draftCapacityRejected
  case draftCapacityEvicted
  case shellTornDown
  case unknownDestination
}

public struct ShellRecoveryState: Equatable, Sendable {
  public let destinationID: String
  public let memoryState: ShellMemoryState
  public let reason: ShellMemoryReason
  public let canRecoverURL: Bool
  public let recoveryURL: URL?
  public let hasInMemoryDraft: Bool

  public init(
    destinationID: String,
    memoryState: ShellMemoryState,
    reason: ShellMemoryReason,
    canRecoverURL: Bool,
    recoveryURL: URL?,
    hasInMemoryDraft: Bool
  ) {
    self.destinationID = destinationID
    self.memoryState = memoryState
    self.reason = reason
    self.canRecoverURL = canRecoverURL
    self.recoveryURL = recoveryURL
    self.hasInMemoryDraft = hasInMemoryDraft
  }
}

/// Small in-memory store for drafts the host wants to survive a web process restart.
/// It holds opaque text and is never written to disk or sent over the bridge.
public struct ShellDraftStore: Equatable, Sendable {
  public let maxTabs: Int
  public let maxEntryBytes: Int
  private var entries: [(id: String, text: String)] = []

  public init(maxTabs: Int = 5, maxEntryBytes: Int = 65_536) {
    self.maxTabs = max(1, maxTabs)
    self.maxEntryBytes = max(0, maxEntryBytes)
  }

  public var count: Int { entries.count }

  /// Returns `false` and keeps the previous draft when `id` is empty or `text` is too large.
  public mutating func save(_ text: String, for id: String) -> Bool {
    saveWithResult(text, for: id).saved
  }

  /// Host-identifiable save outcome reporting UTF-8 byte count, failure reason, eviction,
  /// and whether an existing draft for `id` was preserved on failure.
  public mutating func saveWithResult(_ text: String, for id: String) -> ShellDraftSaveResult {
    let byteCount = text.utf8.count
    guard !id.isEmpty else {
      return ShellDraftSaveResult(
        saved: false,
        failure: .emptyDestination,
        byteCount: byteCount,
        maxEntryBytes: maxEntryBytes,
        evictedDestinationID: nil,
        preservedPreviousDraft: false
      )
    }
    guard byteCount <= maxEntryBytes else {
      return ShellDraftSaveResult(
        saved: false,
        failure: .oversize,
        byteCount: byteCount,
        maxEntryBytes: maxEntryBytes,
        evictedDestinationID: nil,
        preservedPreviousDraft: draft(for: id) != nil
      )
    }
    remove(id)
    entries.append((id: id, text: text))
    var evicted: String?
    if entries.count > maxTabs {
      evicted = entries.first?.id
      entries.removeFirst(entries.count - maxTabs)
    }
    return ShellDraftSaveResult(
      saved: true,
      failure: nil,
      byteCount: byteCount,
      maxEntryBytes: maxEntryBytes,
      evictedDestinationID: evicted,
      preservedPreviousDraft: false
    )
  }

  public func draft(for id: String) -> String? {
    entries.last { $0.id == id }?.text
  }

  /// Reads the draft and refreshes its recency for LRU eviction parity.
  public mutating func draftAndTouch(for id: String) -> String? {
    guard let index = entries.lastIndex(where: { $0.id == id }) else { return nil }
    let entry = entries.remove(at: index)
    entries.append(entry)
    return entry.text
  }

  public mutating func remove(_ id: String) {
    entries.removeAll { $0.id == id }
  }

  public mutating func removeAll() { entries.removeAll() }

  public static func == (lhs: ShellDraftStore, rhs: ShellDraftStore) -> Bool {
    lhs.maxTabs == rhs.maxTabs && lhs.maxEntryBytes == rhs.maxEntryBytes
      && lhs.entries.elementsEqual(rhs.entries) { $0.id == $1.id && $0.text == $1.text }
  }
}

public struct ShellMetrics: Equatable, Sendable {
  public fileprivate(set) var begunTransitions = 0
  public fileprivate(set) var committedTransitions = 0
  public fileprivate(set) var cancelledTransitions = 0
  public fileprivate(set) var rejectedDuplicateCommits = 0
  public fileprivate(set) var rejectedStaleCallbacks = 0
  public fileprivate(set) var rejectedUntrustedFrames = 0
  public fileprivate(set) var ignoredInactiveMessages = 0
  /// Loads begun plus `"navigate"` messages posted.
  public fileprivate(set) var navigationsEmitted = 0
  public fileprivate(set) var backPops = 0
  public fileprivate(set) var restoredDrafts = 0
  /// Total time from `ready` to `commit`.
  public fileprivate(set) var nativeTransitionNanoseconds: UInt64 = 0
  /// Total time from `begin` to `ready`.
  public fileprivate(set) var pageContentNanoseconds: UInt64 = 0
}

/// State machine behind the shell. It owns the bridge sessions and decides which document,
/// tab and gesture is current; UIKit and WebKit code only carries out its answers.
///
/// A load stays provisional until `commit`. The committed session keeps working until then,
/// so a cancelled load changes nothing the user can see. All methods are synchronous and
/// free of callbacks, which makes the type safe to replay in tests.
public struct ShellCoordinator: Equatable, Sendable {
  private struct Provisional: Equatable, Sendable {
    let transition: ShellTransition
    var activates: Bool
    let beganAt: UInt64
    var readyAt: UInt64?
  }

  /// State of one web view.
  private struct Slot: Equatable, Sendable {
    var session: BridgeSession
    var provisional: Provisional?
    var committedTransitionID: UInt64?
    /// Destination the committed document shows. `nil` while a shared page is navigating itself.
    var documentDestinationID: String?
    var hasDocument = false
    var needsRecovery = false
    var isLive = false
    var isEditing = false
    var mayHoldDraft = false
    var historyDepth = 0
    var viewport: ShellViewport?
    var insetBottom: Double?
    var lastLossReason: ShellMemoryReason?
    var lostUnsavedDraftDestinationID: String?

    mutating func resetDocumentState() {
      viewport = nil
      insetBottom = nil
      isEditing = false
      mayHoldDraft = false
    }
  }

  public let config: ShellConfig
  public let mode: ShellMode
  public private(set) var activeDestinationID: String
  public private(set) var lifecycleState: ShellLifecycleState = .active
  public private(set) var isTornDown = false
  public private(set) var activeObserverCount = 0
  public private(set) var drafts: ShellDraftStore
  public private(set) var backGesture: ShellBackGesture?
  /// Gesture the caller has acted on, until the page starts loading or `settleBack` is called.
  public private(set) var pendingBackID: UInt64?
  public private(set) var metrics = ShellMetrics()
  public private(set) var clockNanoseconds: UInt64 = 0

  private var slots: [String: Slot] = [:]
  private var lastCommittedURLs: [String: URL] = [:]
  private var failedURLs: [String: URL] = [:]
  private var draftCapacityIssues: [String: ShellMemoryReason] = [:]
  private var lastUsed: [String: UInt64] = [:]
  private var useCounter: UInt64 = 0
  private var lastTransitionID: UInt64 = 0
  private var lastGestureID: UInt64 = 0

  public init(
    config: ShellConfig,
    mode: ShellMode = .perTab,
    supportedVersions: [BridgeProtocolVersion] = BridgeProtocol.supportedVersions,
    capabilities: [String] = ["navigation"],
    drafts: ShellDraftStore = ShellDraftStore()
  ) {
    self.config = config
    self.mode = mode
    self.drafts = drafts
    // ShellConfig guarantees at least one destination.
    let ids = config.destinations.map(\.id)
    activeDestinationID = ids.first ?? ""
    let session = BridgeSession(supportedVersions: supportedVersions, capabilities: capabilities)
    for id in ids { slots[slotKey(for: id)] = Slot(session: session) }
    touch(activeDestinationID)
  }

  /// Identifies the web view that serves a destination. Destination IDs are never empty.
  func slotKey(for destinationID: String) -> String {
    mode == .sharedWebView ? "" : destinationID
  }

  // MARK: Reading state

  public func session(for destinationID: String) -> BridgeSession? {
    slots[slotKey(for: destinationID)]?.session
  }

  public func provisionalTransition(for destinationID: String) -> ShellTransition? {
    slots[slotKey(for: destinationID)]?.provisional?.transition
  }

  public func lastCommittedURL(for destinationID: String) -> URL? {
    lastCommittedURLs[destinationID]
  }

  public func needsRecovery(_ destinationID: String) -> Bool {
    slots[slotKey(for: destinationID)]?.needsRecovery ?? false
  }

  public func isEditing(_ destinationID: String) -> Bool {
    slots[slotKey(for: destinationID)]?.isEditing ?? false
  }

  /// Pages the user can go back through, counted from commits. WebKit's own list is
  /// authoritative on a device; replays use this one.
  public func historyDepth(for destinationID: String) -> Int {
    slots[slotKey(for: destinationID)]?.historyDepth ?? 0
  }

  /// `true` while the committed document belongs to this destination and has not failed.
  public func isDocumentCurrent(for destinationID: String) -> Bool {
    guard let slot = slots[slotKey(for: destinationID)] else { return false }
    return slot.hasDocument && !slot.needsRecovery && slot.documentDestinationID == destinationID
  }

  /// Whether this destination's page may change what the user sees: it is the active tab, the
  /// app is active, and the committed document really belongs to it. While a shared web view
  /// moves to another tab, the page still in it belongs to neither.
  public func canCauseVisibleEffects(_ destinationID: String) -> Bool {
    !isTornDown && destinationID == activeDestinationID && lifecycleState == .active
      && isDocumentCurrent(for: destinationID)
  }

  public var activeViewCount: Int { slots.values.filter(\.isLive).count }

  /// The page may hide its own navigation controls only while this is `true`.
  public var chromeTakeoverConfirmed: Bool {
    session(for: activeDestinationID)?.chromeTakeoverConfirmed ?? false
  }

  /// Distinguishes recoverable WebContent process/eviction states from unrecoverable
  /// memory loss (teardown, unsaved WebContent-only edits, or draft capacity limits).
  public func recoveryState(for destinationID: String) -> ShellRecoveryState {
    if isTornDown {
      return ShellRecoveryState(
        destinationID: destinationID,
        memoryState: .unrecoverableMemory,
        reason: .shellTornDown,
        canRecoverURL: false,
        recoveryURL: nil,
        hasInMemoryDraft: false
      )
    }
    guard config.acceptsDestination(destinationID), let slot = slots[slotKey(for: destinationID)]
    else {
      return ShellRecoveryState(
        destinationID: destinationID,
        memoryState: .unrecoverableMemory,
        reason: .unknownDestination,
        canRecoverURL: false,
        recoveryURL: nil,
        hasInMemoryDraft: false
      )
    }
    let hasDraft = drafts.draft(for: destinationID) != nil
    let targetURL = recoveryURL(for: destinationID)
    if slot.needsRecovery {
      if slot.lostUnsavedDraftDestinationID == destinationID && !hasDraft {
        return ShellRecoveryState(
          destinationID: destinationID,
          memoryState: .unrecoverableMemory,
          reason: .unsavedWebContentLost,
          canRecoverURL: targetURL != nil,
          recoveryURL: targetURL,
          hasInMemoryDraft: false
        )
      }
      return ShellRecoveryState(
        destinationID: destinationID,
        memoryState: .recoverableProcess,
        reason: slot.lastLossReason ?? .processTerminated,
        canRecoverURL: targetURL != nil,
        recoveryURL: targetURL,
        hasInMemoryDraft: hasDraft
      )
    }
    if !slot.hasDocument, slot.lastLossReason == .cleanViewEvicted {
      return ShellRecoveryState(
        destinationID: destinationID,
        memoryState: .recoverableProcess,
        reason: .cleanViewEvicted,
        canRecoverURL: targetURL != nil,
        recoveryURL: targetURL,
        hasInMemoryDraft: hasDraft
      )
    }
    if let issue = draftCapacityIssues[destinationID] {
      return ShellRecoveryState(
        destinationID: destinationID,
        memoryState: .unrecoverableMemory,
        reason: issue,
        canRecoverURL: targetURL != nil,
        recoveryURL: targetURL,
        hasInMemoryDraft: hasDraft
      )
    }
    return ShellRecoveryState(
      destinationID: destinationID,
      memoryState: .healthy,
      reason: .active,
      canRecoverURL: false,
      recoveryURL: targetURL,
      hasInMemoryDraft: hasDraft
    )
  }

  /// Where Retry goes: the URL that failed, then the last one that worked, then the start.
  public func recoveryURL(for destinationID: String) -> URL? {
    guard let destination = config.destination(id: destinationID) else { return nil }
    return failedURLs[destinationID] ?? lastCommittedURLs[destinationID]
      ?? config.startURL(for: destination)
  }

  /// Metadata to inject for a load that has not committed. The committed session is untouched.
  public func handshake(for transition: ShellTransition) -> BridgeHandshake? {
    guard var session = self.session(for: transition.destinationID) else { return nil }
    session.beginDocumentLoad(epoch: transition.epoch)
    return session.currentHandshake
  }

  // MARK: Clock and resources

  /// Moves the clock used for metrics. It never goes backwards.
  public mutating func setClock(nanoseconds: UInt64) {
    clockNanoseconds = max(clockNanoseconds, nanoseconds)
  }

  public mutating func setActiveObserverCount(_ count: Int) {
    activeObserverCount = isTornDown ? 0 : max(0, count)
  }

  public mutating func noteViewCreated(for destinationID: String) {
    guard !isTornDown, config.acceptsDestination(destinationID) else { return }
    slots[slotKey(for: destinationID)]?.isLive = true
  }

  // MARK: Transitions

  /// Starts a provisional load, replacing any unfinished load in the same web view.
  /// Returns `nil`, changing nothing, for an untrusted URL, an unknown destination, a reused
  /// epoch, a recovery while hidden, or a hidden tab trying to use the shared web view.
  public mutating func begin(
    destinationID: String,
    url: URL,
    kind: ShellTransitionKind,
    epoch: String
  ) -> ShellTransition? {
    guard canBegin(destinationID: destinationID, url: url, epoch: epoch) else { return nil }
    if kind == .recovery {
      guard lifecycleState != .background, destinationID == activeDestinationID else { return nil }
    }
    let key = slotKey(for: destinationID)
    let activates = kind.activatesDestination && destinationID != activeDestinationID
    if mode == .sharedWebView, destinationID != activeDestinationID, !activates { return nil }
    if activates { _ = interruptLoads(selecting: destinationID) }
    if activates || destinationID == activeDestinationID {
      if kind != .back { backGesture = nil }
      pendingBackID = nil
    }

    lastTransitionID += 1
    let transition = ShellTransition(
      id: lastTransitionID, epoch: epoch, destinationID: destinationID, url: url, kind: kind)
    slots[key]?.isLive = true
    slots[key]?.provisional = Provisional(
      transition: transition, activates: activates, beganAt: clockNanoseconds, readyAt: nil)
    metrics.begunTransitions += 1
    metrics.navigationsEmitted += 1
    return transition
  }

  private func canBegin(destinationID: String, url: URL, epoch: String) -> Bool {
    guard !isTornDown, !epoch.isEmpty, config.acceptsDestination(destinationID),
      config.permits(url), let slot = slots[slotKey(for: destinationID)]
    else { return false }
    return epoch != slot.session.epoch && epoch != slot.provisional?.transition.epoch
  }

  public mutating func markReady(transitionID: UInt64, epoch: String) -> ShellCallbackOutcome {
    guard let key = provisionalKey(transitionID, epoch: epoch),
      let provisional = slots[key]?.provisional
    else {
      metrics.rejectedStaleCallbacks += 1
      return .stale
    }
    guard provisional.readyAt == nil else { return .duplicate }
    slots[key]?.provisional?.readyAt = clockNanoseconds
    metrics.pageContentNanoseconds += clockNanoseconds - provisional.beganAt
    return .applied
  }

  /// Makes a ready load the committed document. Each transition can commit at most once.
  /// Pass the final `url` when redirects may have changed it.
  public mutating func commit(
    transitionID: UInt64, epoch: String, url: URL? = nil
  ) -> ShellCallbackOutcome {
    guard let key = provisionalKey(transitionID, epoch: epoch), var slot = slots[key],
      let provisional = slot.provisional
    else {
      if slots.values.contains(where: {
        $0.committedTransitionID == transitionID && $0.session.epoch == epoch
      }) {
        metrics.rejectedDuplicateCommits += 1
        return .duplicate
      }
      metrics.rejectedStaleCallbacks += 1
      return .stale
    }
    guard let readyAt = provisional.readyAt else { return .notReady }
    let transition = provisional.transition
    let finalURL = url ?? transition.url
    guard config.permits(finalURL) else {
      // The old document is gone and the new one is not trusted, so nothing may use the bridge.
      slots[key]?.provisional = nil
      loseDocument(key, reason: .loadFailed)
      return .untrusted
    }

    switch transition.kind {
    case .back: slot.historyDepth = max(0, slot.historyDepth - 1)
    case .link, .deepLink, .tabSwitch: if slot.hasDocument { slot.historyDepth += 1 }
    case .initial, .reload, .recovery: break
    }
    slot.provisional = nil
    slot.session.beginDocumentLoad(epoch: transition.epoch)
    slot.committedTransitionID = transition.id
    slot.hasDocument = true
    slot.needsRecovery = false
    slot.lastLossReason = nil
    slot.lostUnsavedDraftDestinationID = nil
    slot.resetDocumentState()

    var shown = transition.destinationID
    if provisional.activates {
      _ = interruptLoads(selecting: shown)
      activeDestinationID = shown
      touch(shown)
    } else if mode == .sharedWebView, transition.kind == .back,
      let match = destination(startingAt: finalURL)
    {
      // Shared history spans tabs. Follow it so the native tab matches the page.
      shown = match.id
      activeDestinationID = shown
      touch(shown)
    }
    slot.documentDestinationID = shown
    slots[key] = slot
    lastCommittedURLs[shown] = finalURL
    failedURLs[transition.destinationID] = nil
    metrics.committedTransitions += 1
    metrics.nativeTransitionNanoseconds += clockNanoseconds - readyAt
    if transition.kind == .recovery {
      draftCapacityIssues[shown] = nil
      if drafts.draft(for: shown) != nil { metrics.restoredDrafts += 1 }
    }
    return .applied
  }

  /// Drops an unfinished load. The committed epoch, session, focus and drafts stay as they were.
  public mutating func cancel(transitionID: UInt64, epoch: String) -> ShellCallbackOutcome {
    guard let key = provisionalKey(transitionID, epoch: epoch) else {
      metrics.rejectedStaleCallbacks += 1
      return .stale
    }
    discardProvisional(key)
    return .applied
  }

  /// A current load failed for real, so the tab shows Retry. A late failure of a replaced
  /// load is `.stale` and must not affect the page that replaced it.
  public mutating func fail(transitionID: UInt64, epoch: String) -> ShellCallbackOutcome {
    guard let key = provisionalKey(transitionID, epoch: epoch),
      let transition = slots[key]?.provisional?.transition
    else {
      metrics.rejectedStaleCallbacks += 1
      return .stale
    }
    failedURLs[transition.destinationID] = transition.url
    slots[key]?.provisional = nil
    loseDocument(key, reason: .loadFailed)
    return .applied
  }

  /// The committed document broke after it committed, or an untracked one replaced it.
  /// Any unfinished load continues.
  public mutating func invalidateDocument(for destinationID: String) {
    loseDocument(slotKey(for: destinationID), reason: .loadFailed)
  }

  private func provisionalKey(_ transitionID: UInt64, epoch: String) -> String? {
    guard !isTornDown else { return nil }
    return slots.first {
      $0.value.provisional?.transition.id == transitionID
        && $0.value.provisional?.transition.epoch == epoch
    }?.key
  }

  private mutating func discardProvisional(_ key: String) {
    guard slots[key]?.provisional != nil else { return }
    slots[key]?.provisional = nil
    metrics.cancelledTransitions += 1
  }

  private mutating func loseDocument(
    _ key: String, reason: ShellMemoryReason, lostUnsavedDraftDestinationID: String? = nil
  ) {
    guard var slot = slots[key] else { return }
    slot.session.invalidate()
    slot.hasDocument = false
    slot.documentDestinationID = nil
    slot.needsRecovery = true
    slot.lastLossReason = reason
    slot.lostUnsavedDraftDestinationID = lostUnsavedDraftDestinationID
    slot.resetDocumentState()
    slots[key] = slot
    if key == slotKey(for: activeDestinationID) { clearBack() }
  }

  private func destination(startingAt url: URL) -> Destination? {
    let path = NavigationPolicy.documentPath(url)
    return config.destinations.first {
      NavigationPolicy.documentPath(config.startURL(for: $0)) == path
    }
  }

  // MARK: Tabs

  /// Changes the active tab and says what its web view must do. Selecting the active tab
  /// again never navigates. A web request updates the tab without echoing a message back.
  public mutating func selectDestination(
    _ destinationID: String, source: ShellSelectionSource = .native
  ) -> ShellSelection? {
    guard !isTornDown, config.acceptsDestination(destinationID) else { return nil }
    let wasActive = destinationID == activeDestinationID
    let interrupted = interruptLoads(selecting: destinationID)
    if !wasActive { clearBack() }
    activeDestinationID = destinationID
    touch(destinationID)
    let action = selectionAction(for: destinationID, source: source, wasActive: wasActive)
    return ShellSelection(destinationID: destinationID, action: action, interrupted: interrupted)
  }

  private mutating func selectionAction(
    for id: String, source: ShellSelectionSource, wasActive: Bool
  ) -> ShellSelectionAction {
    let key = slotKey(for: id)
    guard var slot = slots[key], let destination = config.destination(id: id),
      let recoveryURL = self.recoveryURL(for: id)
    else { return .stay }
    if slot.provisional != nil { return .show }
    if slot.needsRecovery { return wasActive ? .stay : .load(recoveryURL, .recovery) }
    guard slot.hasDocument else {
      return .load(recoveryURL, lastCommittedURLs[id] == nil ? .initial : .recovery)
    }
    if wasActive || mode == .perTab { return .show }

    defer { slots[key] = slot }
    if source == .web {
      slot.documentDestinationID = id
      slot.session.cancelPendingNavigation()
      return .show
    }
    if slot.documentDestinationID == id {
      slot.session.cancelPendingNavigation()
      return .show
    }
    if let request = slot.session.beginNavigationRequest(to: id, config: config) {
      slot.documentDestinationID = nil
      metrics.navigationsEmitted += 1
      return .postNavigate(request)
    }
    slot.session.cancelPendingNavigation()
    return .load(config.startURL(for: destination), .tabSwitch)
  }

  /// Discards loads that selecting a destination makes pointless: anything for another tab in
  /// the shared web view, and recoveries of other tabs. Other hidden loads continue, but may
  /// no longer take over the selection when they commit.
  private mutating func interruptLoads(selecting destinationID: String) -> [String] {
    var interrupted: [String] = []
    for key in slots.keys.sorted() {
      guard let provisional = slots[key]?.provisional,
        provisional.transition.destinationID != destinationID
      else { continue }
      if mode == .sharedWebView || provisional.transition.kind == .recovery {
        discardProvisional(key)
        interrupted.append(provisional.transition.destinationID)
      } else {
        slots[key]?.provisional?.activates = false
      }
    }
    return interrupted
  }

  /// Selects the matching destination and begins at most one load.
  /// Pass the web view's current URL so a fragment-only link keeps the document.
  public mutating func openDeepLink(
    _ url: URL, epoch: String, currentURL: URL? = nil
  ) -> ShellDeepLink? {
    guard let destination = NavigationPolicy.deepLinkDestination(for: url, config: config),
      canBegin(destinationID: destination.id, url: url, epoch: epoch)
    else { return nil }
    let id = destination.id
    let current = currentURL ?? lastCommittedURLs[id]
    let staysInDocument = isDocumentCurrent(for: id)
      && provisionalTransition(for: id) == nil
      && NavigationPolicy.isSameDocumentNavigation(from: current, to: url)
    let interrupted = interruptLoads(selecting: id)
    clearBack()
    activeDestinationID = id
    touch(id)
    slots[slotKey(for: id)]?.session.cancelPendingNavigation()
    if staysInDocument {
      metrics.navigationsEmitted += 1
      return ShellDeepLink(destinationID: id, transition: nil, interrupted: interrupted)
    }
    guard let transition = begin(destinationID: id, url: url, kind: .deepLink, epoch: epoch)
    else { return nil }
    return ShellDeepLink(destinationID: id, transition: transition, interrupted: interrupted)
  }

  /// Builds the payload for a `.postNavigate` action.
  public func navigatePayload(for request: PendingNavigationRequest) -> [String: Any]? {
    session(for: request.tab)?.makeNavigatePayload(for: request)
  }

  /// Returns `true` when the page never answered and the caller should load the tab instead.
  public mutating func handleNavigationAckTimeout(for request: PendingNavigationRequest) -> Bool {
    guard !isTornDown, request.tab == activeDestinationID else { return false }
    return slots[slotKey(for: request.tab)]?.session.handleNavigationAckTimeout(for: request)
      ?? false
  }

  /// Returns `true` once, when this document's handshake expired.
  public mutating func handleHandshakeTimeout(for destinationID: String, epoch: String) -> Bool {
    let key = slotKey(for: destinationID)
    guard !isTornDown, let session = slots[key]?.session, session.epoch == epoch, session.isActive,
      !session.didCompleteHandshake
    else { return false }
    slots[key]?.session.handleHandshakeTimeout()
    return true
  }

  /// Records an in-page URL change so recovery returns to the same place.
  public mutating func noteCurrentURL(_ url: URL?, for destinationID: String) {
    // During a load WebKit reports the URL it is going to, which has not committed.
    guard !isTornDown, let url, config.permits(url), isDocumentCurrent(for: destinationID),
      provisionalTransition(for: destinationID) == nil
    else { return }
    lastCommittedURLs[destinationID] = url
  }

  private mutating func touch(_ destinationID: String) {
    useCounter += 1
    lastUsed[destinationID] = useCounter
  }

  // MARK: Back

  private mutating func clearBack() {
    backGesture = nil
    pendingBackID = nil
  }

  /// Starts one back gesture for the active tab. Returns `nil` while another gesture or back
  /// navigation is running. Pass WebKit's `canGoBack`; replays default to the counted
  /// history.
  public mutating func beginBackGesture(canGoBack: Bool? = nil) -> ShellBackGesture? {
    guard !isTornDown, backGesture == nil, pendingBackID == nil, let slot = slots[slotKey(for: activeDestinationID)],
      slot.provisional?.transition.kind != .back, canGoBack ?? (slot.historyDepth > 0)
    else { return nil }
    lastGestureID += 1
    let gesture = ShellBackGesture(
      id: lastGestureID, destinationID: activeDestinationID, epoch: slot.session.epoch)
    backGesture = gesture
    return gesture
  }

  /// Returns `true` exactly once per gesture. The caller then goes back one page.
  public mutating func commitBackGesture(id: UInt64) -> Bool {
    guard !isTornDown, let gesture = backGesture, gesture.id == id else { return false }
    backGesture = nil
    guard gesture.destinationID == activeDestinationID,
      session(for: gesture.destinationID)?.epoch == gesture.epoch
    else { return false }
    metrics.backPops += 1
    pendingBackID = id
    return true
  }

  /// Allows the next gesture after a back navigation that never began a load, because it
  /// stayed in the same document or was refused.
  public mutating func settleBack(id: UInt64) {
    if pendingBackID == id { pendingBackID = nil }
  }

  /// Ends a gesture without navigating.
  public mutating func cancelBackGesture(id: UInt64) -> Bool {
    guard backGesture?.id == id else { return false }
    backGesture = nil
    return true
  }

  // MARK: Messages

  /// The only entry point for page messages. Frame trust is checked first, then visibility,
  /// then the committed session.
  public mutating func receive(
    _ body: [String: Any], frame: BridgeFrameInfo, from destinationID: String
  ) -> ShellMessageResult {
    let key = slotKey(for: destinationID)
    guard !isTornDown, config.acceptsDestination(destinationID), var slot = slots[key]
    else { return .ignored }

    // Without a document the session has no epoch, so it rejects and counts the message itself.
    if frame.isTrusted(by: config), slot.hasDocument, !canCauseVisibleEffects(destinationID),
      let type = body["type"] as? String,
      ["navigate", "menu", "action", "haptic", "sheet"].contains(type)
    {
      metrics.ignoredInactiveMessages += 1
      return .ignored
    }

    let delivery = slot.session.receiveDelivery(body, frame: frame, config: config)
    var target: String?
    switch delivery {
    case .rejected(let reason):
      slots[key] = slot
      if reason == .untrustedFrame { metrics.rejectedUntrustedFrames += 1 }
      return .rejected(reason)
    case .message(.handshake):
      slot.viewport = nil
      slot.insetBottom = nil
    case .message(.navigated(let tab, _)):
      slot.documentDestinationID = tab
    case .message(.navigate(let tab, _)):
      target = tab
    default: break
    }
    slots[key] = slot
    guard let target else { return .accepted(delivery, selection: nil) }
    let selection = selectDestination(target, source: .web)
    return .accepted(delivery, selection: selection)
  }

  /// Returns a payload only when the visible page would see a change.
  public mutating func viewportPayload(
    for destinationID: String, viewport: ShellViewport
  ) -> [String: Any]? {
    let key = slotKey(for: destinationID)
    guard !isTornDown, destinationID == activeDestinationID, lifecycleState != .background,
      slots[key]?.viewport != viewport,
      let payload = slots[key]?.session.makeViewportPayload(
        width: viewport.width, height: viewport.height,
        safeArea: viewport.safeArea, keyboard: viewport.keyboard)
    else { return nil }
    slots[key]?.viewport = viewport
    return payload
  }

  /// Keyboard inset for pages that cannot receive `"viewport"`, which carries the same value.
  /// A new page assumes zero, and repeated values are dropped.
  public mutating func insetsPayload(for destinationID: String, bottom: Double) -> [String: Any]? {
    let key = slotKey(for: destinationID)
    guard !isTornDown, destinationID == activeDestinationID, lifecycleState != .background,
      bottom.isFinite, let session = slots[key]?.session,
      session.negotiatedVersion != .v2 || !session.capabilities.contains("viewport")
    else { return nil }
    let inset = min(1000, max(0, bottom))
    guard (slots[key]?.insetBottom ?? 0) != inset,
      let payload = slots[key]?.session.makeInsetsPayload(top: 0, right: 0, bottom: inset, left: 0)
    else { return nil }
    slots[key]?.insetBottom = inset
    return payload
  }

  /// Tells the visible page that native controls are on screen, or that they are going away.
  public mutating func chromePayload(
    for destinationID: String, status: BridgeChromeStatus
  ) -> [String: Any]? {
    let key = slotKey(for: destinationID)
    guard !isTornDown, let session = slots[key]?.session,
      session.chromeTakeoverConfirmed != (status == .confirmed)
    else { return nil }
    if status == .confirmed, !canCauseVisibleEffects(destinationID) { return nil }
    return slots[key]?.session.makeChromeConfirmationPayload(status: status)
  }

  public mutating func lifecyclePayload(for destinationID: String) -> [String: Any]? {
    guard !isTornDown else { return nil }
    return slots[slotKey(for: destinationID)]?.session.makeLifecyclePayload(state: lifecycleState)
  }

  // MARK: Lifecycle, recovery and memory

  /// Moving to the background ends any back gesture and discards unfinished recoveries.
  /// Returns the destinations whose web views should stop loading.
  public mutating func setLifecycle(_ state: ShellLifecycleState) -> [String] {
    guard !isTornDown else { return [] }
    lifecycleState = state
    guard state == .background else { return [] }
    clearBack()
    var interrupted: [String] = []
    for key in slots.keys.sorted() {
      guard let transition = slots[key]?.provisional?.transition, transition.kind == .recovery
      else { continue }
      discardProvisional(key)
      interrupted.append(transition.destinationID)
    }
    return interrupted
  }

  /// Ends the session, the chrome takeover and any unfinished load in this web view.
  /// Drafts and the last committed URL remain for recovery.
  public mutating func handleWebContentProcessTerminated(for destinationID: String) {
    guard !isTornDown, config.acceptsDestination(destinationID) else { return }
    let key = slotKey(for: destinationID)
    let hadUnsavedDraft = (slots[key]?.mayHoldDraft == true) && drafts.draft(for: destinationID) == nil
    if let interrupted = slots[key]?.provisional?.transition {
      // Retry should still reach the page the user was going to.
      if interrupted.kind != .recovery { failedURLs[interrupted.destinationID] = interrupted.url }
      discardProvisional(key)
    }
    loseDocument(
      key, reason: .processTerminated,
      lostUnsavedDraftDestinationID: hadUnsavedDraft ? destinationID : nil)
  }

  /// Begins reloading the active tab after a failure. Interrupting it leaves the tab
  /// recoverable, and its late callbacks are stale.
  public mutating func beginRecovery(for destinationID: String, epoch: String) -> ShellTransition? {
    guard destinationID == activeDestinationID, needsRecovery(destinationID),
      let url = recoveryURL(for: destinationID)
    else { return nil }
    return begin(destinationID: destinationID, url: url, kind: .recovery, epoch: epoch)
  }

  /// Records that the keyboard is up. The page is then assumed to hold unsaved text until
  /// another document commits.
  public mutating func setEditing(_ isEditing: Bool, for destinationID: String) {
    let key = slotKey(for: destinationID)
    guard !isTornDown, slots[key]?.hasDocument == true else { return }
    slots[key]?.isEditing = isEditing
    if isEditing { slots[key]?.mayHoldDraft = true }
  }

  /// Returns `false` for an unknown destination, torn-down shell, or draft over the size limit.
  public mutating func saveDraft(_ text: String, for destinationID: String) -> Bool {
    saveDraftResult(text, for: destinationID).saved
  }

  /// Host-identifiable draft save result distinguishing success, eviction, oversize rejection
  /// (preserving any previous draft), unknown/empty destination, and torn-down state.
  public mutating func saveDraftResult(
    _ text: String, for destinationID: String
  ) -> ShellDraftSaveResult {
    let byteCount = text.utf8.count
    if isTornDown {
      return ShellDraftSaveResult(
        saved: false,
        failure: .tornDown,
        byteCount: byteCount,
        maxEntryBytes: drafts.maxEntryBytes,
        evictedDestinationID: nil,
        preservedPreviousDraft: false
      )
    }
    if destinationID.isEmpty {
      return ShellDraftSaveResult(
        saved: false,
        failure: .emptyDestination,
        byteCount: byteCount,
        maxEntryBytes: drafts.maxEntryBytes,
        evictedDestinationID: nil,
        preservedPreviousDraft: false
      )
    }
    guard config.acceptsDestination(destinationID) else {
      return ShellDraftSaveResult(
        saved: false,
        failure: .unknownDestination,
        byteCount: byteCount,
        maxEntryBytes: drafts.maxEntryBytes,
        evictedDestinationID: nil,
        preservedPreviousDraft: false
      )
    }
    let result = drafts.saveWithResult(text, for: destinationID)
    if result.saved {
      draftCapacityIssues[destinationID] = nil
      if let evicted = result.evictedDestinationID {
        draftCapacityIssues[evicted] = .draftCapacityEvicted
      }
    } else if result.failure == .oversize {
      draftCapacityIssues[destinationID] = .draftCapacityRejected
    }
    return result
  }

  public mutating func clearDraft(for destinationID: String) {
    guard !isTornDown else { return }
    drafts.remove(destinationID)
    draftCapacityIssues[destinationID] = nil
  }

  /// Frees hidden per-tab web views, least recently used first, until `limit` remain.
  /// Tabs that are loading or may hold a draft are kept even if that exceeds the limit.
  /// The caller releases the returned destinations' web views.
  public mutating func evictCleanInactive(keeping limit: Int) -> [String] {
    guard !isTornDown, mode == .perTab else { return [] }
    var excess = activeViewCount - max(1, limit)
    let oldestFirst = config.destinations.map(\.id).sorted {
      lastUsed[$0, default: 0] < lastUsed[$1, default: 0]
    }
    var evicted: [String] = []
    for id in oldestFirst where excess > 0 && id != activeDestinationID {
      guard var slot = slots[id], slot.isLive, slot.provisional == nil, !slot.mayHoldDraft,
        drafts.draft(for: id) == nil
      else { continue }
      slot.session.invalidate()
      slot.hasDocument = false
      slot.documentDestinationID = nil
      slot.isLive = false
      slot.historyDepth = 0
      slot.lastLossReason = .cleanViewEvicted
      slot.lostUnsavedDraftDestinationID = nil
      slot.resetDocumentState()
      slots[id] = slot
      evicted.append(id)
      excess -= 1
    }
    return evicted
  }

  /// Releases everything. Every later call is a no-op and both counts are zero.
  public mutating func teardown() {
    guard !isTornDown else { return }
    for key in slots.keys {
      discardProvisional(key)
      loseDocument(key, reason: .shellTornDown)
      slots[key]?.isLive = false
    }
    clearBack()
    drafts.removeAll()
    draftCapacityIssues.removeAll()
    lastCommittedURLs.removeAll()
    failedURLs.removeAll()
    activeObserverCount = 0
    isTornDown = true
  }
}

/// Platform-neutral navigation ownership tracker used by `WebViewHost`.
/// Tracks allowed main-frame action URLs (for when `WKWebView.url` is `nil` at provisional
/// start) and consumes cancelled main-frame responses once so WebKit's subsequent error-102
/// `didFailProvisionalNavigation` does not double-cancel or inflate `rejectedStaleCallbacks`.
struct ProvisionalNavigationTracker: Equatable, Sendable {
  struct Tracked: Equatable, Sendable {
    let token: UInt64
    let transition: ShellTransition
    var hasReachedPage = false
  }

  enum StartResolution: Equatable, Sendable {
    case ignore
    case promoteRequested(ShellTransition)
    case beginPageLoad(url: URL?, kind: ShellTransitionKind)
  }

  private(set) var requested: Tracked?
  private(set) var started: Tracked?
  private(set) var committedToken: UInt64?
  private var retired: Set<UInt64> = []
  private var retiredThrough: UInt64?
  private var highestSeenToken: UInt64?
  private(set) var nextKind: ShellTransitionKind = .link
  private(set) var nextActionURL: URL?

  private mutating func observe(_ token: UInt64) {
    highestSeenToken = highestSeenToken.map { max($0, token) } ?? token
  }

  func isRetired(_ token: UInt64) -> Bool {
    if token == committedToken { return false }
    if let retiredThrough, token <= retiredThrough { return true }
    return retired.contains(token)
  }

  private mutating func retire(_ token: UInt64) {
    observe(token)
    if let retiredThrough, token <= retiredThrough { return }
    retired.insert(token)
    if retired.count > 64 { compactRetired() }
  }

  private mutating func compactRetired() {
    let minPending = [requested?.token, started?.token].compactMap { $0 }.min()
    if let minPending {
      guard minPending > 0 else { return }
      let floor = minPending - 1
      let cutoff = retiredThrough.map { max($0, floor) } ?? floor
      retiredThrough = cutoff
      retired = retired.filter { $0 > cutoff }
    } else if let highest = highestSeenToken {
      retiredThrough = retiredThrough.map { max($0, highest) } ?? highest
      retired.removeAll()
    }
  }

  mutating func recordRequested(token: UInt64, transition: ShellTransition) {
    observe(token)
    if let requested { retire(requested.token) }
    requested = Tracked(token: token, transition: transition)
  }

  mutating func recordAllowedMainFrameAction(
    url: URL?, kind: ShellTransitionKind, isSameDocument: Bool
  ) {
    if let url, requested?.transition.url == url {
      requested?.hasReachedPage = true
    }
    guard !isSameDocument else { return }
    nextKind = kind
    nextActionURL = url
  }

  mutating func cancelMainFrameAction(url: URL?) -> ShellTransition? {
    nextActionURL = nil
    guard let requested, requested.transition.url == url else { return nil }
    self.requested = nil
    retire(requested.token)
    return requested.transition
  }

  mutating func resolveProvisionalStart(token: UInt64, webViewURL: URL?) -> StartResolution {
    observe(token)
    guard !isRetired(token), token != committedToken else { return .ignore }
    let kind = nextKind
    let actionURL = nextActionURL
    nextKind = .link
    nextActionURL = nil
    if let load = requested {
      if load.token == token {
        requested = nil
        return .promoteRequested(load.transition)
      }
      guard load.hasReachedPage else { return .ignore }
      retire(load.token)
      requested = nil
    }
    return .beginPageLoad(url: actionURL ?? webViewURL, kind: kind)
  }

  mutating func markStarted(token: UInt64, transition: ShellTransition?) {
    observe(token)
    if let prev = started, prev.token != token { retire(prev.token) }
    started = transition.map { Tracked(token: token, transition: $0) }
  }

  mutating func cancelStartedForDisallowedResponse() -> ShellTransition? {
    nextActionURL = nil
    guard let load = started else { return nil }
    started = nil
    retire(load.token)
    return load.transition
  }

  mutating func takeLoad(_ token: UInt64?) -> ShellTransition? {
    guard let token else { return nil }
    if let load = started, load.token == token {
      started = nil
      return load.transition
    }
    if let load = requested, load.token == token {
      requested = nil
      return load.transition
    }
    return nil
  }

  mutating func commit(_ token: UInt64?) -> (isDuplicate: Bool, transition: ShellTransition?) {
    if let token { observe(token) }
    if let token, token == committedToken { return (true, nil) }
    nextActionURL = nil
    let transition = takeLoad(token)
    committedToken = token
    return (false, transition)
  }

  mutating func fail(_ token: UInt64?) -> (transition: ShellTransition?, isCommitted: Bool) {
    if let token { observe(token) }
    let transition = takeLoad(token)
    let isCommitted = token != nil && token == committedToken
    if let token, transition != nil { retire(token) }
    if transition != nil || isCommitted { nextActionURL = nil }
    return (transition, isCommitted)
  }

  mutating func stopLoading() {
    if let requested { retire(requested.token) }
    if let started { retire(started.token) }
    requested = nil
    started = nil
    nextActionURL = nil
  }

  mutating func resetForLostDocument() {
    if let requested { observe(requested.token) }
    if let started { observe(started.token) }
    if let committedToken { observe(committedToken) }
    if let highest = highestSeenToken {
      retiredThrough = retiredThrough.map { max($0, highest) } ?? highest
    }
    requested = nil
    started = nil
    committedToken = nil
    retired.removeAll()
    nextKind = .link
    nextActionURL = nil
  }
}

// MARK: - Deterministic replay

/// A page message for a replay. The harness fills in the negotiated protocol version.
public enum ShellReplayMessage: Equatable, Sendable {
  case handshake(versions: [Int])
  case navigate(tab: String)
  case navigated(tab: String)
  case menu
  case action(revision: Int, id: String)
  case haptic(HapticStyle)
  case sheet(id: String, detents: [SheetDetent])

  fileprivate func body(version: Int, epoch: String, seq: Int?) -> [String: Any] {
    var body: [String: Any] = ["version": version, "epoch": epoch]
    if let seq { body["seq"] = seq }
    switch self {
    case .handshake(let versions):
      body["type"] = "handshake"
      body["supportedVersions"] = versions
    case .navigate(let tab):
      body["type"] = "navigate"
      body["tab"] = tab
    case .navigated(let tab):
      body["type"] = "navigated"
      body["tab"] = tab
    case .menu:
      body["type"] = "menu"
    case .action(let revision, let id):
      body["type"] = "action"
      body["revision"] = revision
      body["id"] = id
    case .haptic(let style):
      body["type"] = "haptic"
      body["style"] = style.rawValue
    case .sheet(let id, let detents):
      body["type"] = "sheet"
      body["id"] = id
      body["detents"] = detents.map(\.rawValue)
    }
    return body
  }
}

/// Transition and gesture IDs count up from 1 in the order they are begun, so a script can
/// name them in advance.
public enum ShellReplayEvent: Equatable, Sendable {
  /// A `nil` URL means the destination's start page.
  case begin(destinationID: String, url: URL?, kind: ShellTransitionKind, epoch: String)
  case ready(transitionID: UInt64, epoch: String)
  case commit(transitionID: UInt64, epoch: String)
  case cancel(transitionID: UInt64, epoch: String)
  case fail(transitionID: UInt64, epoch: String)
  /// Selects a tab. `epoch` is used if that needs a load.
  case select(destinationID: String, epoch: String)
  case deepLink(URL, epoch: String)
  case beginBackGesture
  case commitBackGesture(id: UInt64)
  case cancelBackGesture(id: UInt64)
  case settleBack(id: UInt64)
  case message(
    ShellReplayMessage, from: String, epoch: String, seq: Int?, frame: BridgeFrameInfo)
  case chrome(BridgeChromeStatus, destinationID: String)
  case viewport(ShellViewport, destinationID: String)
  case editing(Bool, destinationID: String)
  case saveDraft(String, destinationID: String)
  case lifecycle(ShellLifecycleState)
  case terminate(destinationID: String)
  case recover(destinationID: String, epoch: String)
  case evict(keeping: Int)
  case observers(Int)
  case advanceClock(nanoseconds: UInt64)
  case teardown
}

public struct ShellReplayReport: Equatable, Sendable {
  public let eventsProcessed: Int
  /// Transitions applied twice. Counted by a separate ledger, not by the coordinator.
  public let duplicateCommits: Int
  /// Replaced, cancelled or wrong-epoch work that was applied. Counted by the same ledger.
  public let staleEpochAccepts: Int
  public let rejectedUntrustedFrames: Int
  public let activeDestinationID: String
  public let activeEpoch: String
  public let chromeTakeoverConfirmed: Bool
  public let activeObserverCount: Int
  public let activeViewCount: Int
  public let restoredDrafts: Int
  public let nativeTransitionNanoseconds: UInt64
  public let metrics: ShellMetrics
}

/// Checks the coordinator from outside. It derives what should be current from the events
/// alone, so a bug in the coordinator's own bookkeeping still shows up in the report.
private struct ReplayLedger {
  let mode: ShellMode
  var begun: [UInt64: ShellTransition] = [:]
  var open: [String: UInt64] = [:]
  var committed: Set<UInt64> = []
  var epochs: [String: String] = [:]
  var duplicateCommits = 0
  var staleEpochAccepts = 0

  func key(_ destinationID: String) -> String {
    mode == .sharedWebView ? "" : destinationID
  }

  mutating func began(_ transition: ShellTransition) {
    if transition.kind.activatesDestination { selected(transition.destinationID) }
    begun[transition.id] = transition
    open[key(transition.destinationID)] = transition.id
  }

  mutating func finished(_ id: UInt64, epoch: String) -> ShellTransition? {
    guard let transition = begun[id], transition.epoch == epoch,
      open[key(transition.destinationID)] == id
    else { return nil }
    open[key(transition.destinationID)] = nil
    return transition
  }

  mutating func applied(_ id: UInt64, epoch: String) {
    if !committed.insert(id).inserted { duplicateCommits += 1 }
    if let transition = finished(id, epoch: epoch) {
      epochs[key(transition.destinationID)] = epoch
    } else {
      staleEpochAccepts += 1
    }
  }

  mutating func selected(_ destinationID: String) {
    let isShared = mode == .sharedWebView
    voidOpen { transition in
      transition.destinationID != destinationID && (isShared || transition.kind == .recovery)
    }
  }

  mutating func voidOpen(where shouldVoid: (ShellTransition) -> Bool) {
    for (key, id) in open {
      if let transition = begun[id], !shouldVoid(transition) { continue }
      open[key] = nil
    }
  }

  mutating func lostDocument(_ destinationID: String) {
    open[key(destinationID)] = nil
    epochs[key(destinationID)] = nil
  }

  mutating func accepted(from destinationID: String, epoch: String) {
    if epochs[key(destinationID)] != epoch { staleEpochAccepts += 1 }
  }
}

extension ShellCoordinator {
  /// Applies events in order. The same events on an equal coordinator give an equal report.
  public mutating func replay(_ events: [ShellReplayEvent]) -> ShellReplayReport {
    var ledger = ReplayLedger(mode: mode)
    for (key, slot) in slots {
      if let transition = slot.provisional?.transition {
        ledger.begun[transition.id] = transition
        ledger.open[key] = transition.id
      }
      if let id = slot.committedTransitionID { ledger.committed.insert(id) }
      if !slot.session.epoch.isEmpty { ledger.epochs[key] = slot.session.epoch }
    }
    for event in events { apply(event, to: &ledger) }
    return ShellReplayReport(
      eventsProcessed: events.count,
      duplicateCommits: ledger.duplicateCommits,
      staleEpochAccepts: ledger.staleEpochAccepts,
      rejectedUntrustedFrames: metrics.rejectedUntrustedFrames,
      activeDestinationID: activeDestinationID,
      activeEpoch: session(for: activeDestinationID)?.epoch ?? "",
      chromeTakeoverConfirmed: chromeTakeoverConfirmed,
      activeObserverCount: activeObserverCount,
      activeViewCount: activeViewCount,
      restoredDrafts: metrics.restoredDrafts,
      nativeTransitionNanoseconds: metrics.nativeTransitionNanoseconds,
      metrics: metrics
    )
  }

  private mutating func apply(_ event: ShellReplayEvent, to ledger: inout ReplayLedger) {
    switch event {
    case .begin(let id, let url, let kind, let epoch):
      guard let target = url ?? config.destination(id: id).map({ config.startURL(for: $0) }),
        let transition = begin(destinationID: id, url: target, kind: kind, epoch: epoch)
      else { return }
      ledger.began(transition)
    case .ready(let id, let epoch):
      _ = markReady(transitionID: id, epoch: epoch)
    case .commit(let id, let epoch):
      if commit(transitionID: id, epoch: epoch) == .applied { ledger.applied(id, epoch: epoch) }
    case .cancel(let id, let epoch):
      _ = cancel(transitionID: id, epoch: epoch)
      _ = ledger.finished(id, epoch: epoch)
    case .fail(let id, let epoch):
      _ = fail(transitionID: id, epoch: epoch)
      if let transition = ledger.finished(id, epoch: epoch) {
        ledger.lostDocument(transition.destinationID)
      }
    case .select(let id, let epoch):
      guard let selection = selectDestination(id) else { return }
      ledger.selected(id)
      if case .load(let url, let kind) = selection.action,
        let transition = begin(destinationID: id, url: url, kind: kind, epoch: epoch)
      {
        ledger.began(transition)
      }
    case .deepLink(let url, let epoch):
      guard let link = openDeepLink(url, epoch: epoch) else { return }
      ledger.selected(link.destinationID)
      if let transition = link.transition { ledger.began(transition) }
    case .beginBackGesture:
      _ = beginBackGesture()
    case .commitBackGesture(let id):
      _ = commitBackGesture(id: id)
    case .cancelBackGesture(let id):
      _ = cancelBackGesture(id: id)
    case .settleBack(let id):
      settleBack(id: id)
    case .message(let message, let sender, let epoch, let seq, let frame):
      let version = session(for: sender)?.negotiatedVersion ?? .v1
      let body = message.body(version: version.rawValue, epoch: epoch, seq: seq)
      if case .accepted(_, let selection) = receive(body, frame: frame, from: sender) {
        ledger.accepted(from: sender, epoch: epoch)
        if let selection { ledger.selected(selection.destinationID) }
      }
    case .chrome(let status, let id):
      _ = chromePayload(for: id, status: status)
    case .viewport(let viewport, let id):
      _ = viewportPayload(for: id, viewport: viewport)
    case .editing(let isEditing, let id):
      setEditing(isEditing, for: id)
    case .saveDraft(let text, let id):
      _ = saveDraft(text, for: id)
    case .lifecycle(let state):
      _ = setLifecycle(state)
      if state == .background { ledger.voidOpen { $0.kind == .recovery } }
    case .terminate(let id):
      handleWebContentProcessTerminated(for: id)
      ledger.lostDocument(id)
    case .recover(let id, let epoch):
      if let transition = beginRecovery(for: id, epoch: epoch) { ledger.began(transition) }
    case .evict(let limit):
      for id in evictCleanInactive(keeping: limit) { ledger.lostDocument(id) }
    case .observers(let count):
      setActiveObserverCount(count)
    case .advanceClock(let nanoseconds):
      let (sum, overflow) = clockNanoseconds.addingReportingOverflow(nanoseconds)
      setClock(nanoseconds: overflow ? .max : sum)
    case .teardown:
      teardown()
      ledger.open.removeAll()
      ledger.epochs.removeAll()
    }
  }
}

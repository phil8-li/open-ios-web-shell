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
  /// `nil` when only the fragment changes or `keepsPage` is `true`, so the current document and
  /// session stay.
  public let transition: ShellTransition?
  public let interrupted: [String]
  /// The page is already open and may hold unsaved text. Show it and load nothing.
  public let keepsPage: Bool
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

  /// The part of the page's safe area that covers this web view, in the same coordinate space.
  /// Bars and the notch cover nothing of a web view that already lies inside the safe area.
  func coveredInsets(in page: ShellRect, safeArea: BridgeInsets) -> BridgeInsets {
    func covered(_ overlap: Double, _ size: Double) -> Double { min(max(0, overlap), max(0, size)) }
    return BridgeInsets(
      top: covered(page.y + safeArea.top - y, height),
      right: covered(x + width - (page.x + page.width - safeArea.right), width),
      bottom: covered(y + height - (page.y + page.height - safeArea.bottom), height),
      left: covered(page.x + safeArea.left - x, width))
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
  /// Documents that Back or Forward brought back from memory with their own session.
  public fileprivate(set) var resumedDocuments = 0
  /// Hidden tabs whose web view was released to free memory.
  public fileprivate(set) var releasedTabs = 0
  /// Released tabs that came back with their history and scroll position.
  public fileprivate(set) var restoredTabs = 0
  /// Main-frame loads that the shell refused.
  public fileprivate(set) var refusedNavigations = 0
  /// Page messages that the shell answered with a `"rejected"` notice.
  public fileprivate(set) var rejectionNotices = 0
  /// Finished HTML pages that had not run the shell's scripts.
  public fileprivate(set) var missingScripts = 0
  /// Loads that the shell began because of such a page. A page with unsaved text is not loaded again.
  public fileprivate(set) var scriptRepairs = 0
}

/// What the shell knows about the text a page holds for one tab. No value means no text.
enum TextState: Equatable, Sendable {
  /// The user typed, and no draft has the result yet. Losing the page loses text.
  case edited
  /// A draft has the text, but the page may hold more.
  case saved
  /// The page said that its draft is all the unsaved text it has. It may be released.
  case covered
}

/// What the shell's own script says about a document. Page code cannot send these.
enum DocumentReport: Equatable, Sendable {
  case new(epoch: String)
  /// Back or Forward showed a document that was still in memory. `hasText`: the user typed in it.
  case back(epoch: String, hasText: Bool = false)
  case edited(epoch: String)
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
    /// The document that returned from memory, if its report arrives before the commit.
    var returning: ReturningDocument?
    /// The page left by sending a form, so the server has the text that was in it.
    var sendsForm = false
  }

  private struct ReturningDocument: Equatable, Sendable {
    var epoch: String
    let hasText: Bool
  }

  /// An address that a returning page took from a tab, until the page says which tab it shows.
  private struct DisplacedURL: Equatable, Sendable {
    let destinationID: String
    let url: URL?
  }

  /// A document the user left, which WebKit may still have in memory. Only Back or Forward in the
  /// same web view brings it back.
  private struct SuspendedDocument: Equatable, Sendable {
    var session: BridgeSession
    var text: [String: TextState]
    let destinationID: String

    var epoch: String { session.epoch }
  }

  private static let maximumSuspendedDocuments = 16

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
    var historyDepth = 0
    var viewport: ShellViewport?
    var insetBottom: Double?
    var lastLossReason: ShellMemoryReason?
    /// By destination, because one shared page can hold text for several tabs.
    var text: [String: TextState] = [:]
    /// Tabs whose text ended with a web process.
    var lostText: Set<String> = []
    /// Back and Forward can show a document from memory with text in it. Until the document says
    /// which one it is, the shell must not release or reload it.
    var isIdentified = false
    /// The document came with Back or Forward and may still turn out to be a suspended one.
    var mayBeSuspended = false
    /// Tab that a shared page showed before the `"navigate"` it has not answered yet.
    var answersFor: String?
    /// Oldest first.
    var suspended: [SuspendedDocument] = []
    /// The suspended document that is still in the web view, behind Retry.
    var hiddenEpoch: String?
    /// The highest number that a message to a forgotten document can have.
    var forgottenSequence = 0
    /// Set by a Back commit in a shared web view.
    var displacedURL: DisplacedURL?

    mutating func resetDocumentState() {
      viewport = nil
      insetBottom = nil
      isEditing = false
      text = [:]
      isIdentified = false
      mayBeSuspended = false
      answersFor = nil
      displacedURL = nil
    }

    func uses(_ epoch: String) -> Bool {
      epoch == session.epoch || epoch == provisional?.transition.epoch
        || suspended.contains { $0.epoch == epoch }
    }

    /// The tab whose content is on the page now.
    var shownDestinationID: String? { documentDestinationID ?? answersFor }

    /// Whether replacing or reloading this document could lose text.
    var mayLoseText: Bool {
      hasDocument && (!isIdentified || text.values.contains { $0 != .covered })
    }

    private var hiddenIndex: Int? {
      hiddenEpoch.flatMap { epoch in suspended.lastIndex { $0.epoch == epoch } }
    }

    var hiddenDocument: SuspendedDocument? { hiddenIndex.map { suspended[$0] } }

    /// Changes the document in the web view if it is this one, also behind Retry.
    mutating func update(
      _ epoch: String, _ change: (inout BridgeSession, inout [String: TextState]) -> Void
    ) {
      if hasDocument, session.epoch == epoch {
        change(&session, &text)
      } else if let index = hiddenIndex, suspended[index].epoch == epoch {
        var document = suspended[index]
        change(&document.session, &document.text)
        suspended[index] = document
      }
    }

    /// Whether a page behind this one, or behind Retry, holds text that no draft has. Only the web
    /// view keeps it, so a release would delete it.
    var holdsTextBehind: Bool {
      suspended.contains { $0.text.values.contains { $0 != .covered } }
    }

    mutating func suspend(fallback destinationID: String, sentForm: Bool = false) {
      guard hasDocument, !session.epoch.isEmpty else { return }
      suspended.append(
        SuspendedDocument(
          session: session, text: sentForm ? [:] : text,
          destinationID: shownDestinationID ?? destinationID))
      if suspended.count > ShellCoordinator.maximumSuspendedDocuments {
        forgottenSequence = max(forgottenSequence, suspended.removeFirst().session.outboundSequence)
      }
    }

    /// WebKit dropped the other documents from its history, so nothing can bring them back.
    mutating func forget(except epochs: Set<String>) {
      suspended.removeAll {
        guard !epochs.contains($0.epoch), $0.epoch != hiddenEpoch else { return false }
        forgottenSequence = max(forgottenSequence, $0.session.outboundSequence)
        return true
      }
    }

    /// The page answers for this tab again, so an older loss no longer describes it.
    mutating func show(_ destinationID: String) {
      documentDestinationID = destinationID
      answersFor = nil
      if !lostText.isEmpty { lostText.remove(destinationID) }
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
  /// Drafts the host app saved. A page cannot load these by itself unless the app offers drafts,
  /// so its tab stays in memory. A draft that the page saved does not keep the tab.
  private var hostDrafts: Set<String> = []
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
    hostDrafts = Set(ids.filter { drafts.draft(for: $0) != nil })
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

  func isCleanlyEvicted(_ destinationID: String) -> Bool {
    guard let slot = slots[slotKey(for: destinationID)] else { return false }
    return !slot.hasDocument && slot.lastLossReason == .cleanViewEvicted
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
    if slot.lostText.contains(destinationID) {
      return ShellRecoveryState(
        destinationID: destinationID,
        memoryState: .unrecoverableMemory,
        reason: .unsavedWebContentLost,
        canRecoverURL: targetURL != nil,
        recoveryURL: targetURL,
        hasInMemoryDraft: hasDraft
      )
    }
    if slot.needsRecovery {
      return ShellRecoveryState(
        destinationID: destinationID,
        memoryState: .recoverableProcess,
        reason: slot.lastLossReason ?? .processTerminated,
        canRecoverURL: targetURL != nil,
        recoveryURL: targetURL,
        hasInMemoryDraft: hasDraft
      )
    }
    if isCleanlyEvicted(destinationID) {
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

  func textState(for destinationID: String) -> TextState? {
    slots[slotKey(for: destinationID)]?.text[destinationID]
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

  /// The tab whose content the page in this web view shows. A shared page that has not answered a
  /// tab change still shows the previous one.
  func shownDestinationID(for destinationID: String) -> String {
    slots[slotKey(for: destinationID)]?.shownDestinationID ?? destinationID
  }

  /// The document in this web view: the one on screen, or the one that is still there behind Retry.
  /// `nil` if there is none that the shell knows.
  func presentDocument(for destinationID: String) -> (session: BridgeSession, destinationID: String)? {
    guard let slot = slots[slotKey(for: destinationID)] else { return nil }
    if !slot.session.epoch.isEmpty {
      return (slot.session, slot.shownDestinationID ?? destinationID)
    }
    return slot.hiddenDocument.map { ($0.session, $0.destinationID) }
  }

  /// WebKit's history holds only these documents, and the one on screen.
  mutating func noteHistory(_ epochs: Set<String>, for destinationID: String) {
    slots[slotKey(for: destinationID)]?.forget(except: epochs)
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
    return !slot.uses(epoch)
  }

  /// An epoch names one document, so a web view that still knows it cannot use it again.
  func isEpochInUse(_ epoch: String, for destinationID: String) -> Bool {
    slots[slotKey(for: destinationID)]?.uses(epoch) ?? false
  }

  /// The page sent a form with POST to start this load. Its text is with the server then.
  mutating func noteFormSent(transitionID: UInt64, epoch: String) {
    guard let key = provisionalKey(transitionID, epoch: epoch) else { return }
    slots[key]?.provisional?.sendsForm = true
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
    case .back:
      slot.historyDepth = max(0, slot.historyDepth - 1)
      slot.suspend(fallback: transition.destinationID)
    case .link, .deepLink, .tabSwitch:
      if slot.hasDocument { slot.historyDepth += 1 }
      slot.suspend(fallback: transition.destinationID, sentForm: provisional.sendsForm)
    case .initial, .reload, .recovery: break
    }
    let left = slot.hasDocument ? slot.session.epoch : ""
    slot.hiddenEpoch = nil
    slot.provisional = nil
    slot.session.beginDocumentLoad(epoch: transition.epoch)
    slot.committedTransitionID = transition.id
    slot.hasDocument = true
    slot.needsRecovery = false
    slot.lastLossReason = nil
    slot.resetDocumentState()
    // Only Back and Forward can show a document from memory. Any other load makes a new one.
    slot.mayBeSuspended = transition.kind == .back
    slot.isIdentified = !slot.mayBeSuspended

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
    slot.show(shown)
    if mode == .sharedWebView, slot.mayBeSuspended {
      slot.displacedURL = DisplacedURL(destinationID: shown, url: lastCommittedURLs[shown])
    }
    slots[key] = slot
    lastCommittedURLs[shown] = finalURL
    failedURLs[transition.destinationID] = nil
    metrics.committedTransitions += 1
    metrics.nativeTransitionNanoseconds += clockNanoseconds - readyAt
    if transition.kind == .recovery {
      draftCapacityIssues[shown] = nil
      if drafts.draft(for: shown) != nil { metrics.restoredDrafts += 1 }
    }
    // The page that the user left cannot be the one that returned.
    if let returning = provisional.returning, returning.epoch != left {
      _ = showAgain(returning, in: key)
    }
    return .applied
  }

  /// Finds out which document an early report was about, just before the commit that shows it.
  /// `naming` gets the epoch of the report and that of the new session. `false` without such a report.
  @discardableResult
  mutating func nameReturningDocument(
    for destinationID: String, _ naming: (_ epoch: String, _ shown: String) -> String
  ) -> Bool {
    let key = slotKey(for: destinationID)
    guard let provisional = slots[key]?.provisional, let returning = provisional.returning
    else { return false }
    slots[key]?.provisional?.returning?.epoch = naming(
      returning.epoch, provisional.transition.epoch)
    return true
  }

  /// What the shell's own script reported. Returns `true` when Back or Forward brought a document
  /// back. Its session, text and tab then replace those of the commit that showed it.
  ///
  /// `naming` corrects the epoch of a report that is not about the session on screen. It gets that
  /// epoch and the one of the document on screen, see `WebViewHost.documentEpoch`.
  mutating func documentReported(
    _ report: DocumentReport, for destinationID: String,
    naming: (_ epoch: String, _ shown: String) -> String = { epoch, _ in epoch }
  ) -> Bool {
    let key = slotKey(for: destinationID)
    guard !isTornDown, let slot = slots[key] else { return false }
    switch report {
    case .new(let epoch):
      if slot.hasDocument, slot.session.epoch == epoch { identify(key) }
    case .back(let epoch, let hasText):
      var returning = ReturningDocument(epoch: epoch, hasText: hasText)
      let isShown = slot.hasDocument && slot.session.epoch == epoch
      if isShown { identify(key) }
      if !isShown, slot.mayBeSuspended {
        returning.epoch = naming(epoch, slot.session.epoch)
        return showAgain(returning, in: key)
      } else if slot.provisional?.transition.kind == .back {
        // The next page can use the name of this one, so the commit decides.
        slots[key]?.provisional?.returning = returning
      }
    case .edited(let name):
      let shown = slot.hasDocument ? slot.session.epoch : slot.hiddenEpoch ?? ""
      let epoch = name == shown ? name : naming(name, shown)
      if slot.hasDocument, slot.session.epoch == epoch {
        slots[key]?.text[slot.shownDestinationID ?? destinationID] = .edited
      } else if let index = slot.suspended.firstIndex(where: { $0.epoch == epoch }) {
        slots[key]?.suspended[index].text[slot.suspended[index].destinationID] = .edited
      }
    }
    return false
  }

  /// The document finished loading. One that runs no script, such as a PDF, reports nothing else.
  mutating func documentFinished(for destinationID: String) {
    let key = slotKey(for: destinationID)
    if slots[key]?.hasDocument == true { identify(key) }
  }

  private mutating func identify(_ key: String) {
    slots[key]?.isIdentified = true
    slots[key]?.mayBeSuspended = false
    slots[key]?.displacedURL = nil
  }

  /// A document returned from WebKit's memory. If the shell forgot it, because it remembers a limited
  /// number, it gets a new session under its own epoch and has to connect again. What was in it is not
  /// known, so typed text counts as unsaved.
  private mutating func showAgain(_ document: ReturningDocument, in key: String) -> Bool {
    if let slot = slots[key], slot.mayBeSuspended, slot.session.epoch == document.epoch {
      // Nobody knows this page, so it keeps the session of the commit.
      if document.hasText {
        slots[key]?.text[slot.shownDestinationID ?? activeDestinationID] = .edited
      }
      identify(key)
      return false
    }
    if resume(document.epoch, in: key) { return true }
    guard !document.epoch.isEmpty, let slot = slots[key], slot.mayBeSuspended else { return false }
    let id = slot.shownDestinationID ?? activeDestinationID
    slots[key]?.resetDocumentState()
    slots[key]?.session.beginAgain(epoch: document.epoch, after: slot.forgottenSequence)
    slots[key]?.isIdentified = true
    if document.hasText { slots[key]?.text[id] = .edited }
    metrics.resumedDocuments += 1
    return true
  }

  /// `false`, changing nothing, unless this web view suspended the document.
  private mutating func resume(_ epoch: String, in key: String) -> Bool {
    guard !epoch.isEmpty, var slot = slots[key],
      let index = slot.suspended.firstIndex(where: { $0.epoch == epoch })
    else { return false }
    let document = slot.suspended.remove(at: index)
    if let displaced = slot.displacedURL, displaced.destinationID != document.destinationID {
      // The commit wrote the address of this page to the tab that the user left.
      lastCommittedURLs[document.destinationID] = lastCommittedURLs[displaced.destinationID]
      lastCommittedURLs[displaced.destinationID] = displaced.url
    }
    slot.resetDocumentState()
    slot.session = document.session
    slot.session.resume()
    slot.text = document.text
    slot.hasDocument = true
    slot.needsRecovery = false
    slot.lastLossReason = nil
    slot.isIdentified = true
    slot.hiddenEpoch = nil
    slot.show(document.destinationID)
    slots[key] = slot
    if mode == .sharedWebView, slot.provisional == nil,
      activeDestinationID != document.destinationID
    {
      activeDestinationID = document.destinationID
      touch(document.destinationID)
    }
    metrics.resumedDocuments += 1
    return true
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
    hideDocument(key)
    return .applied
  }

  /// The active tab has no page of its own, for example because its load was cancelled. The page
  /// of another tab may still be in the web view, so keep what is known about it.
  mutating func hideDocument(for destinationID: String) {
    hideDocument(slotKey(for: destinationID))
  }

  /// Shows Retry in front of a document that is still in the web view. Back, or in a shared web
  /// view its own tab, brings it back.
  private mutating func hideDocument(_ key: String) {
    let epoch = slots[key]?.session.epoch ?? ""
    slots[key]?.suspend(fallback: activeDestinationID)
    let isKept = slots[key]?.suspended.last?.epoch == epoch && !epoch.isEmpty
    let hidden = isKept ? epoch : slots[key]?.hiddenEpoch
    loseDocument(key, reason: .loadFailed)
    slots[key]?.hiddenEpoch = hidden
  }

  /// The document on screen stopped in the middle of its load. Text that the user typed until then is
  /// still in it, behind Retry.
  mutating func documentBroke(for destinationID: String) {
    let key = slotKey(for: destinationID)
    if slots[key]?.text.isEmpty == false {
      hideDocument(key)
    } else {
      loseDocument(key, reason: .loadFailed)
    }
  }

  /// A document that the shell did not expect took the place of this one. Back can still show it.
  mutating func documentReplaced(for destinationID: String) {
    let key = slotKey(for: destinationID)
    slots[key]?.suspend(fallback: destinationID)
    loseDocument(key, reason: .loadFailed)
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

  private mutating func loseDocument(_ key: String, reason: ShellMemoryReason) {
    guard var slot = slots[key] else { return }
    slot.session.invalidate()
    slot.hasDocument = false
    slot.documentDestinationID = nil
    slot.needsRecovery = true
    slot.lastLossReason = reason
    slot.hiddenEpoch = nil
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
    // The page of this tab is still behind the other tab's Retry button, with its text.
    if mode == .sharedWebView, slot.needsRecovery, !wasActive, let hidden = slot.hiddenDocument,
      hidden.destinationID == id, resume(hidden.epoch, in: key)
    {
      return .show
    }
    if slot.needsRecovery { return wasActive ? .stay : .load(recoveryURL, .recovery) }
    guard slot.hasDocument else {
      return .load(recoveryURL, lastCommittedURLs[id] == nil ? .initial : .recovery)
    }
    if wasActive || mode == .perTab { return .show }

    defer { slots[key] = slot }
    if source == .web {
      slot.show(id)
      slot.session.cancelPendingNavigation()
      return .show
    }
    if slot.documentDestinationID == id {
      slot.session.cancelPendingNavigation()
      return .show
    }
    if let request = slot.session.beginNavigationRequest(to: id, config: config) {
      slot.answersFor = slot.shownDestinationID
      slot.documentDestinationID = nil
      metrics.navigationsEmitted += 1
      return .postNavigate(request)
    }
    slot.session.cancelPendingNavigation()
    return .load(lastCommittedURLs[id] ?? config.startURL(for: destination), .tabSwitch)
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
  /// Pass the web view's current URL so a fragment-only link keeps the document. It is ignored
  /// during a load, because WebKit then reports the URL it is going to.
  public mutating func openDeepLink(
    _ url: URL, epoch: String, currentURL: URL? = nil
  ) -> ShellDeepLink? {
    guard let destination = NavigationPolicy.deepLinkDestination(for: url, config: config),
      canBegin(destinationID: destination.id, url: url, epoch: epoch)
    else { return nil }
    let id = destination.id
    let key = slotKey(for: id)
    guard let slot = slots[key] else { return nil }
    // Loading the page again would delete the text in it. The page is also there while another load
    // runs, while it owes an answer to a tab change, and behind Retry.
    let isShown = slot.hasDocument && slot.shownDestinationID == id
    let hidden = slot.hiddenDocument.flatMap {
      !slot.hasDocument && $0.destinationID == id && !$0.text.isEmpty ? $0 : nil
    }
    let holdsText = isShown ? !slot.text.isEmpty || !slot.isIdentified : hidden != nil
    let isCurrent = isDocumentCurrent(for: id)
    let current = (isCurrent && slot.provisional == nil ? currentURL : nil) ?? lastCommittedURLs[id]
    let staysInDocument = (isCurrent || holdsText)
      && NavigationPolicy.isSameDocumentNavigation(from: current, to: url)
    let keepsPage = holdsText && NavigationPolicy.isSameURL(current, url)
    var interrupted = interruptLoads(selecting: id)
    clearBack()
    activeDestinationID = id
    touch(id)
    guard staysInDocument || keepsPage else {
      slots[key]?.session.cancelPendingNavigation()
      guard let transition = begin(destinationID: id, url: url, kind: .deepLink, epoch: epoch)
      else { return nil }
      return ShellDeepLink(
        destinationID: id, transition: transition, interrupted: interrupted, keepsPage: false)
    }
    if slots[key]?.provisional != nil {
      discardProvisional(key)
      interrupted.append(id)
    }
    if isShown { slots[key]?.show(id) }
    if let hidden, resume(hidden.epoch, in: key) { failedURLs[id] = nil }
    if let request = slot.session.pendingNavigation, request.tab != id {
      // The page may still change to the other tab, so tell it that the user came back.
      let config = self.config
      _ = slots[key]?.session.beginNavigationRequest(to: id, config: config)
      metrics.navigationsEmitted += 1
    } else {
      slots[key]?.session.cancelPendingNavigation()
    }
    if staysInDocument { metrics.navigationsEmitted += 1 }
    return ShellDeepLink(
      destinationID: id, transition: nil, interrupted: interrupted, keepsPage: keepsPage)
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

  /// Whether a load after an unanswered request would delete text. A busy page looks the same as a
  /// dead one, so the caller asks it first and then calls `giveUpNavigation`.
  func shouldKeepPage(for request: PendingNavigationRequest) -> Bool {
    guard !isTornDown, request.tab == activeDestinationID,
      let slot = slots[slotKey(for: request.tab)], slot.session.pendingNavigation == request
    else { return false }
    return slot.answersFor != nil && slot.mayLoseText
  }

  /// Selects the tab that the page still shows. Returns the request that tells the page so, or
  /// `nil` when `request` is no longer the open one. The page keeps its text either way, so this
  /// second request needs no answer.
  mutating func giveUpNavigation(_ request: PendingNavigationRequest) -> PendingNavigationRequest? {
    guard shouldKeepPage(for: request), let previous = slots[slotKey(for: request.tab)]?.answersFor
    else { return nil }
    let key = slotKey(for: previous)
    let config = self.config
    clearBack()
    activeDestinationID = previous
    touch(previous)
    slots[key]?.show(previous)
    metrics.navigationsEmitted += 1
    return slots[key]?.session.beginNavigationRequest(to: previous, config: config)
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
    guard provisionalTransition(for: destinationID) == nil else { return }
    noteShownURL(url, for: destinationID)
  }

  /// The same for a caller that knows the address of the page on screen also during a load.
  mutating func noteShownURL(_ url: URL?, for destinationID: String) {
    guard !isTornDown, let url, config.permits(url), isDocumentCurrent(for: destinationID)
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
      slot.show(tab)
    case .message(.navigate(let tab, _)):
      target = tab
    default: break
    }
    slots[key] = slot
    guard let target else { return .accepted(delivery, selection: nil) }
    let selection = selectDestination(target, source: .web)
    return .accepted(delivery, selection: selection)
  }

  /// Why a message had no effect, when its page should hear about it. Messages of other documents
  /// and answers that nobody waits for stay silent.
  func refusal(of body: [String: Any], result: ShellMessageResult) -> MessageRefusal? {
    switch result {
    case .accepted: return nil
    case .ignored: return lifecycleState == .active ? .hidden : .inactive
    case .rejected(let reason):
      switch reason {
      case .invalidPayload: return .invalid
      case .unsupportedVersion: return .unsupportedVersion
      case .missingCapability: return .missingCapability
      case .unknownDestination: return .unknownDestination
      // Without a `seq` only a repeated action is stale.
      case .staleSequence: return body["seq"] == nil ? .duplicate : .staleSequence
      case .fallbackActive, .untrustedFrame, .staleEpoch, .unsolicitedAcknowledgement,
        .staleAcknowledgement:
        return nil
      }
    }
  }

  /// The notice for a refused message, `nil` for pages that did not negotiate version 2.
  mutating func rejectedPayload(
    for body: [String: Any], reason: MessageRefusal, from destinationID: String
  ) -> [String: Any]? {
    guard !isTornDown, let session = slots[slotKey(for: destinationID)]?.session else { return nil }
    if let epoch = body["epoch"] as? String, epoch != session.epoch { return nil }
    // The page chose this text, so it gets back at most 64 UTF-16 units, and no half character.
    var type = (body["type"] as? String ?? "").utf16.prefix(64)
    if let last = type.last, UTF16.isLeadSurrogate(last) { type.removeLast() }
    let ref = BridgeSession.strictInt(body["seq"]).flatMap {
      BridgeSession.safeIntegers.contains($0) ? $0 : nil
    }
    guard
      let payload = session.makeRejectedPayload(
        of: String(decoding: type, as: UTF16.self), reason: reason, ref: ref)
    else { return nil }
    metrics.rejectionNotices += 1
    return payload
  }

  /// The user typed in a frame of the page on screen. A frame does not know the epoch of its page.
  mutating func frameEdited(for destinationID: String) {
    guard let epoch = presentDocument(for: destinationID)?.session.epoch else { return }
    _ = documentReported(.edited(epoch: epoch), for: destinationID)
  }

  mutating func noteRefusedNavigation() { metrics.refusedNavigations += 1 }

  mutating func noteMissingScripts() { metrics.missingScripts += 1 }

  mutating func noteScriptRepair() { metrics.scriptRepairs += 1 }

  mutating func noteRestoredTab() { metrics.restoredTabs += 1 }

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
    if let interrupted = slots[key]?.provisional?.transition {
      // Retry should still reach the page the user was going to.
      if interrupted.kind != .recovery { failedURLs[interrupted.destinationID] = interrupted.url }
      discardProvisional(key)
    }
    if let slot = slots[key] {
      // The pages behind Back lived in the same process.
      for text in [slot.text] + slot.suspended.map(\.text) {
        for (id, state) in text where state == .edited { slots[key]?.lostText.insert(id) }
      }
    }
    slots[key]?.suspended.removeAll()
    loseDocument(key, reason: .processTerminated)
  }

  /// Begins reloading the active tab after a failure. Interrupting it leaves the tab
  /// recoverable, and its late callbacks are stale.
  public mutating func beginRecovery(for destinationID: String, epoch: String) -> ShellTransition? {
    guard destinationID == activeDestinationID, needsRecovery(destinationID),
      let url = recoveryURL(for: destinationID)
    else { return nil }
    return begin(destinationID: destinationID, url: url, kind: .recovery, epoch: epoch)
  }

  /// Records that the keyboard is up. The page is then assumed to hold unsaved text until a draft
  /// has it or another document commits.
  public mutating func setEditing(_ isEditing: Bool, for destinationID: String) {
    let key = slotKey(for: destinationID)
    guard !isTornDown, slots[key]?.hasDocument == true else { return }
    slots[key]?.isEditing = isEditing
    if isEditing, let slot = slots[key] {
      slots[key]?.text[slot.shownDestinationID ?? destinationID] = .edited
    }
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
      hostDrafts.insert(destinationID)
      let key = slotKey(for: destinationID)
      if slots[key]?.text[destinationID] != nil { slots[key]?.text[destinationID] = .saved }
      draftCapacityIssues[destinationID] = nil
      if let evicted = result.evictedDestinationID {
        draftCapacityIssues[evicted] = .draftCapacityEvicted
      }
    } else if result.failure == .oversize {
      draftCapacityIssues[destinationID] = .draftCapacityRejected
    }
    return result
  }

  /// The drafts of `ShellDraftOptions` refused a text, for any of their limits. The text is still in
  /// the page only, so nothing else may change here.
  mutating func noteDraftRefused(for destinationID: String) {
    guard !isTornDown, config.acceptsDestination(destinationID) else { return }
    draftCapacityIssues[destinationID] = .draftCapacityRejected
  }

  /// The tabs whose text ended with the process of this web view, and no page has replaced yet.
  func tabsWithLostText(for destinationID: String) -> Set<String> {
    slots[slotKey(for: destinationID)]?.lostText ?? []
  }

  public mutating func clearDraft(for destinationID: String) {
    guard !isTornDown else { return }
    drafts.remove(destinationID)
    hostDrafts.remove(destinationID)
    draftCapacityIssues[destinationID] = nil
    uncoverText(for: destinationID)
  }

  /// The app removed a draft, but the page may still show its text.
  mutating func uncoverText(for destinationID: String) {
    let key = slotKey(for: destinationID)
    if slots[key]?.text[destinationID] != nil { slots[key]?.text[destinationID] = .edited }
  }

  /// Finishes the handshake of the page behind Retry, so that it can still save its text. `false` if
  /// this is another page or it has no version in common with the app.
  mutating func connectHidden(
    _ body: [String: Any], epoch: String, frame: BridgeFrameInfo, for destinationID: String
  ) -> BridgeDelivery? {
    let key = slotKey(for: destinationID)
    guard !isTornDown, slots[key]?.hiddenEpoch == epoch else { return nil }
    var delivery: BridgeDelivery?
    let config = self.config
    slots[key]?.update(epoch) { session, _ in
      delivery = session.receiveDelivery(body, frame: frame, config: config)
    }
    return delivery
  }

  /// The page changed one of its drafts. With `coversPage` it said that it holds no other unsaved
  /// text. That is only true for the document that said it, so another `epoch` changes nothing. The
  /// document can also be the one behind Retry.
  mutating func pageDraftChanged(
    isRemoved: Bool, for destinationID: String, coversPage: Bool, epoch: String
  ) {
    guard !isTornDown else { return }
    slots[slotKey(for: destinationID)]?.update(epoch) { _, text in
      if coversPage {
        // After a remove no unsaved text is left, so an edit without a draft is no text at all. Text
        // that a draft of another tab has is still on the page.
        for (id, state) in text { text[id] = isRemoved && state == .edited ? nil : .covered }
        text[destinationID] = isRemoved ? nil : .covered
      } else if !isRemoved {
        text[destinationID] = .saved
      } else if text[destinationID] != nil {
        text[destinationID] = .edited
      }
    }
  }

  /// Copies a draft that a page saved or the storage loaded, so `drafts` and `recoveryState` know
  /// it. The page can load such a draft again, so it does not keep the tab in memory.
  mutating func adoptDraft(_ text: String?, for destinationID: String) {
    guard !isTornDown, config.acceptsDestination(destinationID),
      drafts.draft(for: destinationID) != text
    else { return }
    if let text {
      guard drafts.save(text, for: destinationID) else { return }
      draftCapacityIssues[destinationID] = nil
    } else {
      drafts.remove(destinationID)
    }
    hostDrafts.remove(destinationID)
  }

  /// Whether releasing this tab's web view loses nothing.
  private func canRelease(_ destinationID: String, _ slot: Slot) -> Bool {
    guard slot.isLive, slot.provisional == nil else { return false }
    guard !slot.mayLoseText, !slot.holdsTextBehind else { return false }
    return !slot.text.isEmpty || !hostDrafts.contains(destinationID)
  }

  /// Frees hidden per-tab web views, least recently used first, until `limit` remain.
  /// Tabs that are loading or may hold unsaved text are kept even if that exceeds the limit.
  /// The caller releases the returned destinations' web views.
  public mutating func evictCleanInactive(keeping limit: Int) -> [String] {
    guard !isTornDown, mode == .perTab else { return [] }
    var excess = activeViewCount - max(1, limit)
    let oldestFirst = config.destinations.map(\.id).sorted {
      lastUsed[$0, default: 0] < lastUsed[$1, default: 0]
    }
    var evicted: [String] = []
    for id in oldestFirst where excess > 0 && id != activeDestinationID {
      guard var slot = slots[id], canRelease(id, slot) else { continue }
      slot.session.invalidate()
      slot.hasDocument = false
      slot.documentDestinationID = nil
      slot.isLive = false
      slot.historyDepth = 0
      slot.lastLossReason = .cleanViewEvicted
      slot.suspended.removeAll()
      slot.resetDocumentState()
      slots[id] = slot
      metrics.releasedTabs += 1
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
      slots[key]?.suspended.removeAll()
      slots[key]?.lostText.removeAll()
      slots[key]?.isLive = false
    }
    clearBack()
    drafts.removeAll()
    hostDrafts.removeAll()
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
  /// A saved session was given to the web view. WebKit names no navigation for it, so the next
  /// start with this URL is that load.
  private(set) var restoring: ShellTransition?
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
    restoring = nil
  }

  mutating func recordRestoring(_ transition: ShellTransition) {
    if let requested { retire(requested.token) }
    requested = nil
    restoring = transition
  }

  /// WebKit is on its way to another document, so its URL no longer names the one on screen.
  var isLeavingPage: Bool { started != nil || nextActionURL != nil }

  /// The load of this URL that the shell asked for and WebKit has not started.
  func shellLoad(of url: URL?) -> ShellTransition? {
    [restoring, requested?.transition].compactMap { $0 }.first { $0.url == url }
  }

  /// Returns the restore if WebKit has not started it, and forgets it.
  mutating func takeRestoring() -> ShellTransition? {
    defer { restoring = nil }
    return restoring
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

  /// WebKit dropped the load that it asked for, for example because the page called `window.stop()`.
  mutating func forgetAction() {
    nextKind = .link
    nextActionURL = nil
  }

  mutating func cancelMainFrameAction(url: URL?) -> ShellTransition? {
    nextActionURL = nil
    if let restoring, restoring.url == url { return takeRestoring() }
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
    if let transition = takeRestoring(), transition.url == actionURL ?? webViewURL {
      return .promoteRequested(transition)
    }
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
    restoring = nil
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
    restoring = nil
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

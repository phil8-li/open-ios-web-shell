/// The shell's own script in each main-frame document. It runs in a content world that page code
/// cannot see, and it tells the shell which document is on screen and that the user typed. In a frame
/// it only tells that the user typed.
///
/// A document can run the scripts of more than one load, see `WebViewHost.stage`. The last one speaks.
enum DocumentScripts {
  /// Registered in the client's content world only.
  static let handlerName = "webShellDocument"

  static func makeScript(epoch: String) -> String {
    let epochJSON = BridgeProtocol.jsonString(for: [epoch]) ?? "[\"\"]"
    return """
      (function() {
        var epoch = (\(epochJSON))[0];
        var hasText = false;
        var own = window.__webShellDocument = {};
        function post(kind) {
          if (window.__webShellDocument !== own) return;
          window.webkit.messageHandlers.\(handlerName).postMessage(
            { kind: kind, epoch: epoch, hasText: hasText });
        }
        // The epoch belongs to the main frame. A frame can load while the next page is on its way,
        // and then the epoch in this script is not the one of its page.
        var isFrame = window !== window.top, typed = isFrame ? "frame-edited" : "edited";
        if (!isFrame) {
          post("new");
          // Runs again when Back or Forward shows this document from memory, before the page's own
          // handlers. The script keeps the epoch the document was loaded with.
          window.addEventListener("pageshow", function(event) {
            if (event.persisted) post("back");
          }, true);
        }
        // At most two reports in one turn: the first edit at once, and later ones together at the
        // end, because the page may save a draft between them.
        var isWaiting = false, hasMore = false;
        function edited() {
          hasText = true;
          if (isWaiting) { hasMore = true; return; }
          isWaiting = true;
          post(typed);
          queueMicrotask(function() {
            isWaiting = false;
            if (hasMore) { hasMore = false; post(typed); }
          });
        }
        ["input", "change", "compositionstart"].forEach(function(name) {
          window.addEventListener(name, edited, true);
        });
      })();
      """
  }

  /// Reads a message of the script. `nil` for anything else.
  static func report(from body: Any) -> DocumentReport? {
    guard let body = body as? [String: Any], let epoch = body["epoch"] as? String, !epoch.isEmpty
    else { return nil }
    switch body["kind"] as? String {
    case "new": return .new(epoch: epoch)
    case "back": return .back(epoch: epoch, hasText: body["hasText"] as? Bool == true)
    case "edited": return .edited(epoch: epoch)
    default: return nil
    }
  }

  static func isEditInFrame(_ body: Any) -> Bool {
    (body as? [String: Any])?["kind"] as? String == "frame-edited"
  }
}

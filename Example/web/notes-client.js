// Connects a Notes draft editor section to /lib/client.js when available.
// Falls back cleanly to shell-demo.js page-memory behavior when served without /lib/client.js.

function describeStatus(status, detail = {}) {
  if (status === "disk") return "Saved on this iPhone";
  if (status === "memory") {
    return detail.error
      ? "Saved in app memory (on-device storage unavailable)"
      : "Saved in app memory";
  }
  if (status === "saving") return "Saving…";
  if (status === "waiting") return "Unsaved changes…";
  if (status === "refused") {
    if (detail.limit === "entry-bytes" && typeof detail.size === "number" && typeof detail.max === "number") {
      const over = Math.max(1, detail.size - detail.max);
      return `Not saved: ${over} ${over === 1 ? "byte" : "bytes"} too long`;
    }
    if (detail.limit === "total-bytes" && typeof detail.size === "number" && typeof detail.max === "number") {
      const over = Math.max(1, detail.size - detail.max);
      return `Not saved: total draft storage is ${over} ${over === 1 ? "byte" : "bytes"} over limit`;
    }
    if (detail.limit === "entries") {
      return `Not saved: reached maximum of ${detail.max ?? 100} saved drafts`;
    }
    return "Not saved: draft limit reached";
  }
  if (status === "conflict") return "Not saved: a newer draft is saved on this iPhone";
  if (status === "failed") return "Not saved: temporary error (will retry)";
  if (status === "unsaved") return "Not saved on this iPhone (plain web mode)";
  return "Ready";
}

let cachedClientModulePromise = null;

function loadClientModule() {
  if (!cachedClientModulePromise) {
    cachedClientModulePromise = import("/lib/client.js").catch(() => null);
  }
  return cachedClientModulePromise;
}

export function attachNotesClient(root, options = {}) {
  if (!root) return null;
  const textarea = root.querySelector("#notes-draft");
  const statusEl = root.querySelector("[data-draft-status]");
  if (!textarea || !statusEl) return null;
  if (textarea.dataset.notesClientAttached === "true") return null;
  textarea.dataset.notesClientAttached = "true";

  const restoreBox = root.querySelector("[data-draft-restore]");
  const restoreText = root.querySelector("[data-draft-restore-text]");
  const applyBtn = root.querySelector("[data-draft-apply]");
  const dismissBtn = root.querySelector("[data-draft-dismiss]");
  const conflictBox = root.querySelector("[data-draft-conflict]");
  const conflictText = root.querySelector("[data-draft-conflict-text]");
  const keepSavedBtn = root.querySelector("[data-conflict-keep-saved]");
  const overwriteBtn = root.querySelector("[data-conflict-overwrite]");
  const shareBtn = root.querySelector("[data-share-note]");
  const clearBtn = root.querySelector("[data-clear-saved-draft]");

  // Capture initial sample and attach the input listener synchronously before any await
  // so text typed while the module loads, the bridge connects, or load() runs is never lost or overwritten.
  const defaultSample = textarea.defaultValue;
  let userEdited = textarea.value !== defaultSample;
  let draftReady = false;
  let activationPromise = null;
  let shareBound = false;
  let controlsBound = false;
  let conflictDraft = null;
  let offeredDraft = null;
  let editor = null;

  textarea.addEventListener("input", () => {
    userEdited = true;
    if (restoreBox) restoreBox.hidden = true;
    if (draftReady && editor) {
      editor.update(textarea.value);
    }
  });

  const ready = (async () => {
    const clientModule = options.clientModule ?? (await loadClientModule());
    if (!clientModule || typeof clientModule.createShellClient !== "function") {
      return null;
    }

    const tab = options.tab ?? "notes";
    const coversPage = options.coversPage !== false;
    let client = null;

    function activateNative() {
      if (!client || client.mode !== "native") return Promise.resolve();
      if (!activationPromise) {
        activationPromise = runActivateNative();
      }
      return activationPromise;
    }

    async function runActivateNative() {

      const canShare = Array.isArray(client.info?.methods) && client.info.methods.includes("share");
      if (canShare && shareBtn && !shareBound) {
        shareBound = true;
        shareBtn.hidden = false;
        shareBtn.addEventListener("click", async () => {
          try {
            const reply = await client.request(
              "share",
              { text: textarea.value },
              { timeoutMs: 300_000 },
            );
            statusEl.textContent = reply && reply.shared === true ? "Shared note" : "Share cancelled";
          } catch (err) {
            const msg = err && typeof err.message === "string" ? err.message : "Share unavailable";
            statusEl.textContent = `Share not completed: ${msg}`;
          }
        });
      }

      const canSaveDrafts = (client.info?.limits?.draftBytes ?? 0) > 0;
      if (!canSaveDrafts) return;

      textarea.dataset.clientManaged = "true";

      if (!controlsBound) {
        controlsBound = true;

        applyBtn?.addEventListener("click", () => {
          if (offeredDraft) {
            textarea.value = offeredDraft.text;
            userEdited = false;
            statusEl.textContent = "Restored saved draft from this iPhone (not sent)";
          }
          if (restoreBox) restoreBox.hidden = true;
        });

        dismissBtn?.addEventListener("click", () => {
          if (restoreBox) restoreBox.hidden = true;
          if (draftReady && editor) editor.update(textarea.value);
        });

        keepSavedBtn?.addEventListener("click", async () => {
          try {
            const latest = await editor.load();
            if (conflictBox) conflictBox.hidden = true;
            conflictDraft = null;
            if (latest && latest.text.length > 0) {
              textarea.value = latest.text;
              statusEl.textContent = "Restored saved draft from this iPhone (not sent)";
            } else {
              statusEl.textContent = "No saved draft on this iPhone; current text is not saved";
            }
          } catch {
            statusEl.textContent = "Could not load saved draft from this iPhone";
          }
        });

        overwriteBtn?.addEventListener("click", async () => {
          const next = await editor.overwrite(textarea.value);
          if (conflictBox && (next === "disk" || next === "memory")) {
            conflictBox.hidden = true;
          }
        });

        clearBtn?.addEventListener("click", async () => {
          textarea.value = "";
          userEdited = false;
          await editor.clear();
          if (restoreBox) restoreBox.hidden = true;
          if (conflictBox) conflictBox.hidden = true;
          statusEl.textContent = "Cleared saved draft";
        });
      }

      try {
        const stored = await editor.load();
        draftReady = true;
        const editedBeforeLoad = userEdited || textarea.value !== defaultSample;
        if (stored && stored.text.length > 0) {
          offeredDraft = stored;
          if (!editedBeforeLoad) {
            // Restore into the editor for review without sending anything automatically.
            textarea.value = stored.text;
            statusEl.textContent = "Restored saved draft from this iPhone (not sent)";
          } else if (restoreBox && restoreText) {
            restoreText.textContent = `A saved draft from this iPhone is available (${stored.text.length} chars). Restore it without sending?`;
            restoreBox.hidden = false;
            statusEl.textContent = "Not saved: choose whether to keep your text or use the saved draft";
          }
        } else if (editedBeforeLoad) {
          // User typed before the handshake or while load() was in flight; save it now.
          editor.update(textarea.value);
        } else {
          statusEl.textContent = "Drafts save automatically on this iPhone";
        }
      } catch {
        statusEl.textContent = "Not saved on this iPhone (could not load stored draft)";
      }
    }

    client = clientModule.createShellClient({
      onMode(mode) {
        if (mode === "native") {
          void activateNative();
        }
      },
    });

    editor = client.draft("notes-main", {
      tab,
      coversPage,
      onStatus(status, detail) {
        statusEl.textContent = describeStatus(status, detail);
        if (status === "conflict" && conflictBox && conflictText) {
          conflictDraft = detail.current ?? null;
          conflictText.textContent = conflictDraft
            ? `Another copy was saved (${conflictDraft.text.length} chars). Choose which text to keep; nothing is sent automatically.`
            : "The saved draft was removed elsewhere. Choose whether to replace it with your text.";
          conflictBox.hidden = false;
        } else if (conflictBox && (status === "disk" || status === "memory")) {
          conflictBox.hidden = true;
          conflictDraft = null;
        }
      },
    });

    const initialMode = await client.ready;
    if (initialMode === "native") {
      await activateNative();
    }
    return client;
  })();

  return { ready };
}

const CONTEXT_MENU_ID = "read-with-phonon";
const PENDING_ACTION_KEY = "pendingSidePanelAction";

async function configureSidePanelBehavior() {
  try {
    await chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true });
  } catch (error) {
    console.error("[Browser Reader] Failed to set side panel behavior:", error);
  }
}

async function registerContextMenus() {
  try {
    await chrome.contextMenus.removeAll();
    chrome.contextMenus.create({
      id: CONTEXT_MENU_ID,
      title: "Read from here with Phonon",
      contexts: ["selection", "page"]
    });
  } catch (error) {
    console.error("[Browser Reader] Failed to register context menus:", error);
  }
}

async function ensureContentScriptInjected(tabId) {
  try {
    const ping = await chrome.tabs.sendMessage(tabId, { type: "PING" });
    if (ping && ping.ok) {
      return { ok: true };
    }
  } catch (_err) {
    // Content script not injected yet on this tab; inject below.
  }

  await chrome.scripting.insertCSS({
    target: { tabId },
    files: ["picker.css"]
  });
  await chrome.scripting.executeScript({
    target: { tabId },
    files: ["content.js"]
  });
  return { ok: true };
}

async function getActiveTab() {
  const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
  return tabs[0] || null;
}

async function forwardToTab(tabId, payload) {
  const targetTabId = tabId || (await getActiveTab())?.id;
  if (!targetTabId) {
    return { ok: false, error: "No active tab found." };
  }

  const tab = await chrome.tabs.get(targetTabId);
  if (!tab.url || /^(chrome|edge|about|chrome-extension):/i.test(tab.url)) {
    return {
      ok: false,
      error: "Cannot inspect browser internal pages. Switch to a regular webpage."
    };
  }

  await ensureContentScriptInjected(targetTabId);
  const response = await chrome.tabs.sendMessage(targetTabId, payload);
  return response || { ok: true };
}

chrome.runtime.onInstalled.addListener(() => {
  (async () => {
    await configureSidePanelBehavior();
    await registerContextMenus();
  })();
});

chrome.runtime.onStartup.addListener(() => {
  (async () => {
    await configureSidePanelBehavior();
  })();
});

// Ensure panel behavior is configured whenever the service worker wakes up.
configureSidePanelBehavior();

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (info.menuItemId !== CONTEXT_MENU_ID) {
    return;
  }

  (async () => {
    try {
      if (tab && typeof tab.windowId === "number") {
        await chrome.sidePanel.open({ windowId: tab.windowId });
      } else if (tab && typeof tab.id === "number") {
        await chrome.sidePanel.open({ tabId: tab.id });
      }

      const action = info.selectionText
        ? {
            kind: "read-selection",
            text: info.selectionText.trim(),
            url: tab?.url || info.pageUrl || "",
            title: tab?.title || "",
            tabId: tab?.id || null,
            createdAt: Date.now()
          }
        : {
            kind: "start-picker",
            url: tab?.url || info.pageUrl || "",
            title: tab?.title || "",
            tabId: tab?.id || null,
            createdAt: Date.now()
          };

      await chrome.storage.session.set({ [PENDING_ACTION_KEY]: action });

      // Also notify the side panel directly if it is already open and listening.
      try {
        await chrome.runtime.sendMessage({
          type: "CONTEXT_MENU_ACTION",
          action
        });
      } catch (_err) {
        // Side panel may still be initializing; it will consume PENDING_ACTION_KEY on load.
      }
    } catch (error) {
      console.error("[Browser Reader] Context menu handler error:", error);
    }
  })();
});

async function handleRuntimeMessage(message) {
  if (!message || !message.type) {
    return { ok: false, error: "Missing message type" };
  }

  switch (message.type) {
    case "ENSURE_CONTENT_SCRIPT": {
      const tabId = message.tabId || (await getActiveTab())?.id;
      if (!tabId) {
        return { ok: false, error: "No active tab found." };
      }
      await ensureContentScriptInjected(tabId);
      return { ok: true, tabId };
    }

    case "FORWARD_TO_TAB": {
      return await forwardToTab(message.tabId, message.payload);
    }

    case "CAPTURE_VISIBLE_TAB": {
      const activeTab = await getActiveTab();
      if (!activeTab) {
        return { ok: false, error: "No active tab to capture." };
      }
      const dataUrl = await chrome.tabs.captureVisibleTab(activeTab.windowId, {
        format: "png"
      });
      return {
        ok: true,
        dataUrl,
        url: activeTab.url || "",
        title: activeTab.title || ""
      };
    }

    case "CONSUME_PENDING_ACTION": {
      const stored = await chrome.storage.session.get(PENDING_ACTION_KEY);
      const action = stored[PENDING_ACTION_KEY] || null;
      if (action) {
        await chrome.storage.session.remove(PENDING_ACTION_KEY);
      }
      return { ok: true, action };
    }

    default:
      // Let other listeners (like the side panel receiving PICKER_RESULT) handle it.
      return null;
  }
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  const handledTypes = new Set([
    "ENSURE_CONTENT_SCRIPT",
    "FORWARD_TO_TAB",
    "CAPTURE_VISIBLE_TAB",
    "CONSUME_PENDING_ACTION"
  ]);

  if (!message || !handledTypes.has(message.type)) {
    return false;
  }

  (async () => {
    try {
      const result = await handleRuntimeMessage(message);
      sendResponse(result);
    } catch (error) {
      sendResponse({
        ok: false,
        error: error instanceof Error ? error.message : String(error)
      });
    }
  })();

  return true;
});

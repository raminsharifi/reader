// A per-window handoff covers both a cold open and a panel that is already mounted.
const menuId = "read-with-phonon";
chrome.runtime.onInstalled.addListener(async () => {
  await chrome.contextMenus.removeAll();
  chrome.contextMenus.create({
    id: menuId, title: "Read with Phonon", contexts: ["selection", "page"]
  });
});
chrome.sidePanel.setPanelBehavior({openPanelOnActionClick: true});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId !== menuId || !tab?.id) return;
  await chrome.sidePanel.open({windowId: tab.windowId});
  await chrome.storage.session.set({
    ["phonon-action-" + tab.windowId]: {
      id: crypto.randomUUID(), tabId: tab.id, time: Date.now(),
      kind: info.selectionText ? "selection" : "tab", url: tab.url
    }
  });
});

chrome.tabs.onRemoved.addListener(id => chrome.storage.session.remove("phonon-position-" + id));

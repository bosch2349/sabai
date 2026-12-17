// The click is what hands over the tab (activeTab). The panel belongs to that tab only.
chrome.sidePanel.setOptions({ enabled: false });
chrome.action.onClicked.addListener(tab => {
  chrome.sidePanel.setOptions({ tabId: tab.id, path: `panel.html?tab=${tab.id}`, enabled: true });
  chrome.sidePanel.open({ tabId: tab.id });
});

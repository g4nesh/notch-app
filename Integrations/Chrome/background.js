const hostName = "com.g4nesh.notch.youtube";
const documents = new Map();
const tabs = new Map();
const touchedDuringStartup = new Set();
let ready = false;
let nativePort;
let reconnectTimer;
let retryDelay = 250;
let lastPlaying = false;
let lastStop = null;
let lastSent;

function publish(heartbeat = false) {
  if (!ready) return;
  const youtubePlaying = [...documents].some(([id, doc]) => doc.playing && !tabs.get(id)?.muted);
  if (lastPlaying && !youtubePlaying) lastStop = Date.now() / 1000;
  lastPlaying = youtubePlaying;
  // Chrome holds a paused tab's audible flag briefly. Only consult that flag for other tabs.
  const otherAudible = [...tabs].some(([id, tab]) => tab.audible && !tab.muted && !documents.has(id));
  const message = {version: 1, youtubePlaying, otherAudible, youtubeTabs: documents.size, lastYouTubeStop: lastStop};
  const encoded = JSON.stringify(message);
  if (nativePort && (heartbeat || encoded !== lastSent)) {
    nativePort.postMessage(message);
    lastSent = encoded;
  }
}

function connectNative() {
  clearTimeout(reconnectTimer);
  if (nativePort) return;
  nativePort = chrome.runtime.connectNative(hostName);
  lastSent = undefined;
  nativePort.onMessage.addListener(() => { retryDelay = 250; });
  nativePort.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    nativePort = undefined;
    reconnectTimer = setTimeout(connectNative, retryDelay);
    retryDelay = Math.min(10000, retryDelay * 2);
  });
  publish();
}

chrome.runtime.onConnect.addListener(port => {
  const sender = port.sender;
  if (port.name !== "youtube-playback" || sender?.id !== chrome.runtime.id ||
      sender.frameId !== 0 || !Number.isInteger(sender.tab?.id)) return;
  const id = sender.tab.id;
  const doc = {playing: false};
  // Ignore late events from the outgoing document during a tab navigation or BFCache restore.
  port.onMessage.addListener(message => {
    if (typeof message?.playing !== "boolean" || documents.get(id) !== doc) return;
    doc.playing = message.playing;
    publish();
  });
  port.onDisconnect.addListener(() => {
    if (documents.get(id) === doc) {
      documents.delete(id);
      publish();
    }
  });
  documents.set(id, doc);
});

function updateTab(tab) {
  tabs.set(tab.id, {audible: tab.audible === true, muted: tab.mutedInfo?.muted === true});
}

chrome.tabs.onUpdated.addListener((id, change, tab) => {
  if (!("audible" in change || "mutedInfo" in change)) return;
  if (!ready) touchedDuringStartup.add(id);
  updateTab(tab);
  publish();
});
chrome.tabs.onRemoved.addListener(id => {
  if (!ready) touchedDuringStartup.add(id);
  tabs.delete(id);
  documents.delete(id);
  publish();
});

chrome.runtime.onInstalled.addListener(async () => {
  const matches = chrome.runtime.getManifest().host_permissions;
  for (const tab of await chrome.tabs.query({url: matches})) {
    // A tab may navigate or close after the query.
    chrome.scripting.executeScript({target: {tabId: tab.id}, files: ["content.js"]}).catch(() => {});
  }
});
chrome.tabs.query({}).then(initial => {
  for (const tab of initial) if (!touchedDuringStartup.has(tab.id)) updateTab(tab);
  touchedDuringStartup.clear();
  ready = true;
  connectNative();
});
setInterval(() => publish(true), 3000);

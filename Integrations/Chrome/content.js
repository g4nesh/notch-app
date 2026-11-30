(() => {
  // Programmatic first-install injection can overlap the manifest's document-start script.
  if (globalThis.__notchYouTubePlayback) return;
  globalThis.__notchYouTubePlayback = true;

  const waiting = new WeakSet();
  let port;
  let reconnect;
  let suspended = false;
  let lastPlaying;
  let activeElements = [];

  function publish() {
    activeElements = [...document.querySelectorAll("video, audio")].filter(media =>
      !media.paused && !media.ended && !media.muted && media.volume > 0 &&
      media.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA && !waiting.has(media));
    const playing = activeElements.length > 0;
    if (port && lastPlaying !== playing) {
      port.postMessage({playing});
      lastPlaying = playing;
    }
  }

  function connect() {
    if (port || suspended || !chrome.runtime.id) return;
    const connection = chrome.runtime.connect({name: "youtube-playback"});
    port = connection;
    connection.onDisconnect.addListener(() => {
      void chrome.runtime.lastError;
      if (port !== connection) return;
      port = undefined;
      if (!suspended && chrome.runtime.id) reconnect = setTimeout(connect, 250);
    });
    lastPlaying = undefined;
    publish();
  }

  function mediaEvent(event) {
    const media = event.target;
    if (!(media instanceof HTMLMediaElement)) return;
    if (event.type === "waiting") waiting.add(media);
    if (["playing", "emptied", "pause", "ended"].includes(event.type)) waiting.delete(media);
    publish();
  }
  for (const type of ["playing", "pause", "ended", "waiting", "volumechange", "emptied", "loadeddata"]) {
    document.addEventListener(type, mediaEvent, true);
  }
  // YouTube's single-page navigation can discard a playing element before its pause is delivered.
  new MutationObserver(() => {
    if (activeElements.some(media => !media.isConnected)) publish();
  }).observe(document, {childList: true, subtree: true});

  window.addEventListener("pagehide", () => {
    suspended = true;
    clearTimeout(reconnect);
    port?.disconnect();
    port = undefined;
  });
  window.addEventListener("pageshow", () => { suspended = false; connect(); });
  connect();
})();

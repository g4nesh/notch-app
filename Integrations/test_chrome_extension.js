const assert = require("node:assert/strict");
const {createHash} = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const directory = path.join(__dirname, "Chrome");
const manifest = JSON.parse(fs.readFileSync(path.join(directory, "manifest.json")));
const extensionID = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex")
  .slice(0, 32).replace(/[a-f0-9]/g, digit => String.fromCharCode(97 + parseInt(digit, 16)));

function event() {
  const handlers = [];
  return {addListener: fn => handlers.push(fn), fire: (...args) => handlers.forEach(fn => fn(...args))};
}

async function worker(initial = []) {
  const sent = [];
  const port = {onMessage: event(), onDisconnect: event(), postMessage: state => sent.push(state)};
  const runtime = {id: extensionID, onConnect: event(), onInstalled: event(), connectNative: () => port};
  const tabs = {query: async () => initial, onUpdated: event(), onRemoved: event()};
  vm.runInNewContext(fs.readFileSync(path.join(directory, "background.js"), "utf8"),
    {chrome: {runtime, tabs}, setInterval() {}, clearTimeout() {}});
  await new Promise(resolve => setImmediate(resolve));
  return {
    tab(id, playing) {
      const doc = {name: "youtube-playback", sender: {id: extensionID, frameId: 0, tab: {id}},
        onMessage: event(), onDisconnect: event()};
      runtime.onConnect.fire(doc);
      doc.onMessage.fire({playing});
      return doc;
    },
    update(id, audible, muted = false) {
      const tab = {id, audible, mutedInfo: {muted}};
      tabs.onUpdated.fire(id, {audible, mutedInfo: {muted}}, tab);
    },
    remove: id => tabs.onRemoved.fire(id),
    latest: () => sent.at(-1)
  };
}

test("the fixed ID matches the native host", () => {
  assert.equal(extensionID, "dodhlgagbfelkankchplgnhkpkelligh");
});

test("a pause overrides YouTube's stale audible bit and preserves unrelated playing tabs", async () => {
  const w = await worker([{id: 1, audible: true}, {id: 2, audible: true}]);
  const yt = w.tab(1, true);
  assert.equal(w.latest().youtubePlaying, true);
  yt.onMessage.fire({playing: false});
  assert.equal(w.latest().youtubePlaying, false);
  assert.ok(w.latest().lastYouTubeStop > 0);
  assert.equal(w.latest().otherAudible, true);
  w.update(2, false);
  assert.equal(w.latest().otherAudible, false);
  yt.onMessage.fire({playing: true});
  assert.equal(w.latest().youtubePlaying, true);
});

test("pausing, muting, replacing and closing tabs use the latest document per tab", async () => {
  const w = await worker([]);
  const first = w.tab(1, true);
  w.tab(2, true);
  first.onMessage.fire({playing: false});
  assert.equal(w.latest().youtubePlaying, true);
  w.update(2, true, true);
  assert.equal(w.latest().youtubePlaying, false);
  w.update(2, true);
  const current = w.tab(2, false);
  first.onMessage.fire({playing: true});
  w.remove(1);
  assert.equal(w.latest().youtubePlaying, false);
  current.onMessage.fire({playing: true});
  assert.equal(w.latest().youtubePlaying, true);
  w.remove(2);
  assert.equal(w.latest().youtubePlaying, false);
  assert.equal(w.latest().youtubeTabs, 0);
});

test("the page reports an already-playing video, its pause, buffering, resume and mute", () => {
  class Media { static HAVE_CURRENT_DATA = 2; }
  const media = Object.assign(new Media(), {paused: false, ended: false, muted: false, volume: 1,
    readyState: 4, isConnected: true});
  const handlers = new Map();
  const states = [];
  vm.runInNewContext(fs.readFileSync(path.join(directory, "content.js"), "utf8"), {
    chrome: {runtime: {id: extensionID, connect: () => ({onDisconnect: event(), postMessage: m => states.push(m.playing)})}},
    document: {querySelectorAll: () => [media], addEventListener: (type, listener) => handlers.set(type, listener)},
    window: {addEventListener() {}}, HTMLMediaElement: Media,
    MutationObserver: class {observe() {}}
  });
  function dispatch(type) { handlers.get(type)({type, target: media}); }
  media.paused = true; dispatch("pause");
  media.paused = false; dispatch("playing");
  dispatch("waiting"); dispatch("playing");
  media.muted = true; dispatch("volumechange");
  assert.deepEqual(states, [true, false, true, false, true, false]);
});

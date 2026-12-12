// Cove's companion. Feeds Cove's native shell with windows, tabs and bookmarks, and does the browser work it asks for.
importScripts('sleep-core.js', 'vpn-click.js');
const PIE = 'jpkfgepcmmchgfbjblnodjhldacghenp';
// The VPNs Cove comes with, fastest first (scripts/vpnbench.mjs measured them). The switch drives the one chosen in
// Settings; the other stays off, so only one ever holds the proxy. Both are free and need no account.
const VPNS = {
  touch: { id: 'bihmplhobchoageeokmgbdihknkjbknd', name: 'Touch VPN', popup: 'panel/index.html' },
  planet: { id: 'hipncndjamdcmphkgngojegjblibadbe', name: 'Planet VPN', popup: 'popup.html' },
};
const VPN_IDS = Object.values(VPNS).map(v => v.id);
// Cove 1.4's VPN. The launcher no longer installs it; it is kept off until the engine removes it.
const OLD_VPN = 'ffbkglfijbcbgblgflchnbphjdllaogb';
const vpn = () => VPNS[settings.vpnProvider] || VPNS.touch;
const OWN = [chrome.runtime.id, 'pfanligfppijdpoblkbpdncdnpfegdbh'];
let port;
let settings = {};

const pref = (key, value) => new Promise(done =>
  chrome.settingsPrivate.setPref(key, value, '', () => done(void chrome.runtime.lastError)));
const quiet = promise => Promise.resolve(promise).catch(() => {});
const sleep = ms => new Promise(r => setTimeout(r, ms));

// One action at a time, so a fast double press cannot run two toggles at once.
const queues = {};
let connecting = false;
// Background tabs Cove opens for its own work (the VPN's connect button, Pie's site pause). Never shown or restored.
const helperTabs = new Set();
// Per-site settings, by hostname. Kept in the profile, so only inside the encrypted volume.
let sites = {};
const loaded = chrome.storage.local.get('sites').then(r => { sites = r.sites || {}; });
// What the engine was started with: Chromium's own dark rendering for web pages, on or off.
let engineDark = true;
// Steps of one kind run in order. Each switch has its own line, so the ad blocker never waits for the VPN to
// connect. A step that never settles gives up after 30 seconds instead of holding up everything behind it.
const serial = (fn, line = 'main') =>
  (queues[line] = (queues[line] || Promise.resolve()).then(() => Promise.race([fn(), sleep(30000)])).catch(() => {}));

// ---------- launcher link ----------
function connect() {
  if (port) return;
  port = chrome.runtime.connectNative('app.cove.host');
  port.onMessage.addListener(onLauncher);
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    port = undefined;
    setTimeout(connect, 2000);
  });
  post({ type: 'role', role: 'companion' });
  reportAudible();
}
const post = m => { try { port?.postMessage(m); } catch { /* reconnect is already scheduled */ } };
const toShell = m => post({ ...m, to: 'shell' });
const toLauncher = m => post({ ...m, to: 'launcher' });

async function onLauncher(m) {
  if (m.type === 'hello') post({ type: 'step', step: 'got hello' });
  await loaded;
  if (m.type === 'hello') {
    const step = s => post({ type: 'step', step: s });
    step('hello');
    if (typeof m.engineDark === 'boolean') engineDark = m.engineDark;
    await useSettings(m.settings || {});
    step('settings');
    await chrome.storage.local.set({ notice: m.notice || '' });
    // None of these may hold back "ready": a page stuck behind a dialog can leave a tab call unanswered.
    const within = p => Promise.race([quiet(p), sleep(4000)]);
    if (m.firstRun) firstRun();
    else await within(restoreAsleep());
    await within(replaceEarlyTabs());
    await within(tidyAfterRestart());
    step('tidied');
    applyExtensions(true);
    post({ type: 'ready' });
    pushAll();
    syncAllDark();
    // Not needed for the first page, so it waits until the window has settled.
    setTimeout(() => quiet(sweepHistory()), 10000);
    chrome.alarms.create('history', { periodInMinutes: 60 });
    chrome.alarms.create('sleep', { periodInMinutes: 1 });
  } else if (m.type === 'settings') {
    await useSettings(m.settings || {});
    chrome.storage.local.set({ notice: m.notice || '' });
  } else if (m.type === 'battery') serial(() => setBattery(m.on));
  else if (m.type === 'state') post({ type: 'state', state: await snapshot() });
  // Reads and tab switches skip the queue so they never wait behind a slow toggle.
  else if (m.type === 'act') (FAST.has(m.do) ? act(m) : serial(() => act(m), m.do === 'setExtension' ? m.which : 'main'));
}

async function useSettings(s) {
  const before = settings;
  settings = s;
  await chrome.storage.local.set({ settings: s });
  if (before.batterySaver !== s.batterySaver) serial(() => setBattery(!!s.batterySaver));
  if (before.darkPages !== undefined && before.darkPages !== s.darkPages) syncAllDark();
  if (before.historyDays !== undefined && before.historyDays !== s.historyDays) quiet(sweepHistory());
  // A new provider takes over at once when the VPN is on.
  if (before.vpnProvider !== undefined && before.vpnProvider !== s.vpnProvider && s.vpn) serial(() => setExtension('vpn', true), 'vpn');
}

/// Pushed to the shell whenever something it draws changes. Short bursts of events are sent once.
const later = {};
const soon = (name, fn, ms = 30) => { clearTimeout(later[name]); later[name] = setTimeout(fn, ms); };
function pushAll() { pushTabs(); pushMarks(); pushExtensions(); pushSites(); }
const pushSites = () => toShell({ type: 'sites', sites });

const host = url => { try { const u = new URL(url); return /^https?:$/.test(u.protocol) ? u.host : ''; } catch { return ''; } };
/// The key for per-site settings: the hostname without a port, as Pie Adblock uses it too.
const hostname = url => { try { const u = new URL(url); return /^https?:$/.test(u.protocol) ? u.hostname : ''; } catch { return ''; } };
const sentIcons = new Set();

async function pushTabs() {
  const windows = await chrome.windows.getAll({ populate: true, windowTypes: ['normal', 'popup', 'app'] });
  const groups = await chrome.tabGroups.query({});
  toShell({
    type: 'tabs',
    windows: windows.map(w => ({
      id: w.id, incognito: w.incognito, type: w.type, focused: w.focused,
      tabs: w.tabs.filter(t => !helperTabs.has(t.id)).map(t => {
        const url = t.pendingUrl || t.url || '';
        return {
          id: t.id, windowId: t.windowId, index: t.index, groupId: t.groupId, title: t.title || '', url, icon: host(url),
          active: t.active, pinned: t.pinned, audible: !!t.audible, muted: !!t.mutedInfo?.muted, loading: t.status === 'loading',
          asleep: !!t.discarded, lastAccessed: t.lastAccessed || 0,
        };
      }),
      groups: groups.filter(g => g.windowId === w.id).map(g => ({ id: g.id, title: g.title || '', color: g.color, collapsed: g.collapsed })),
    })),
  });
  sendIcons(windows.flatMap(w => w.tabs.map(t => t.url || '')));
}

/// Favicons come from the engine's own favicon store inside the encrypted volume, never from the network.
async function sendIcons(urls) {
  const icons = {};
  for (const url of urls) {
    const h = host(url);
    if (!h || sentIcons.has(h)) continue;
    try {
      const u = new URL(chrome.runtime.getURL('/_favicon/'));
      u.searchParams.set('pageUrl', url);
      u.searchParams.set('size', '32');
      const bytes = new Uint8Array(await (await fetch(u)).arrayBuffer());
      let s = '';
      for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
      icons[h] = 'data:image/png;base64,' + btoa(s);
      sentIcons.add(h);
    } catch { /* no icon yet */ }
  }
  if (Object.keys(icons).length) toShell({ type: 'icons', icons });
}

const markTree = n => ({ id: n.id, title: n.title || '', ...(n.url ? { url: n.url } : { children: (n.children || []).map(markTree) }) });
async function pushMarks() {
  const [root] = await chrome.bookmarks.getTree();
  const bar = root.children.find(f => f.folderType === 'bookmarks-bar') || root.children[0];
  const other = root.children.find(f => f.folderType === 'other') || root.children[1] || { id: '', children: [] };
  toShell({ type: 'marks', bar: markTree(bar), other: markTree(other) });
  sendIcons(JSON.stringify(markTree(bar)).match(/https?:[^"]+/g) || []);
}

// Whether the chosen VPN said it is connected the last time its popup was checked, and is still on. The engine's proxy
// setting cannot tell: Touch VPN takes it before it connects. (The manifest keeps the proxy permission it had in 1.4,
// since a profile made then would not start the companion without it.)
let vpnConnected = false;
// Kept for the session too: the worker can stop and start again while the VPN stays connected.
const setVpnConnected = on => { vpnConnected = on; quiet(chrome.storage.session.set({ vpnConnected: on })); };
chrome.storage.session.get('vpnConnected').then(s => { if (s.vpnConnected) vpnConnected = true; }, () => {});
async function proxyTaken() {
  return vpnConnected && !!(await quiet(chrome.management.get(vpn().id)))?.enabled;
}

// False from the start, and again after the ad blocker or a VPN is installed, until the saved switch positions are
// applied. Until then an extension's state is the engine's default, not the user's choice, so the launcher must not save it.
let settled = false;
async function pushExtensions() {
  const all = await chrome.management.getAll();
  const on = id => !!all.find(e => e.id === id)?.enabled;
  const ext = {
    type: 'ext', adblock: on(PIE), vpn: on(vpn().id), proxy: await proxyTaken(), provider: vpn().name, settled,
    list: all.filter(e => e.type === 'extension' && !OWN.includes(e.id) && e.id !== OLD_VPN).map(e => ({
      id: e.id, name: e.name, enabled: e.enabled, role: e.id === PIE ? 'adblock' : VPN_IDS.includes(e.id) ? 'vpn' : '',
    })),
  };
  toShell(ext);
  return ext;
}

for (const e of ['onCreated', 'onRemoved', 'onMoved', 'onActivated', 'onAttached', 'onDetached', 'onReplaced', 'onHighlighted']) {
  chrome.tabs[e].addListener(() => soon('tabs', pushTabs));
}
chrome.tabs.onUpdated.addListener((id, change, tab) => {
  if ('audible' in change) { reportAudible(); heard[id] = Date.now(); }
  if (change.url || change.status === 'loading') siteArrived(tab);
  if (change.status === 'complete' && tab.active) pieFront();
  if (['status', 'title', 'url', 'favIconUrl', 'pinned', 'audible', 'mutedInfo', 'groupId', 'discarded'].some(k => k in change)) soon('tabs', pushTabs);
});
for (const e of ['onCreated', 'onRemoved', 'onFocusChanged', 'onBoundsChanged']) chrome.windows[e].addListener(() => soon('tabs', pushTabs));
chrome.tabs.onActivated.addListener(() => pieFront());
chrome.windows.onFocusChanged.addListener(() => pieFront());
for (const e of ['onCreated', 'onUpdated', 'onRemoved', 'onMoved']) chrome.tabGroups[e].addListener(() => soon('tabs', pushTabs));
for (const e of ['onCreated', 'onRemoved', 'onChanged', 'onMoved', 'onChildrenReordered', 'onImportEnded']) {
  chrome.bookmarks[e].addListener(() => soon('marks', pushMarks));
}
for (const e of ['onEnabled', 'onDisabled', 'onInstalled', 'onUninstalled']) chrome.management[e].addListener(() => soon('ext', pushExtensions, 100));
// An extension that arrives later (first start) takes the saved switch position.
let vpnInstalledAt = 0;
chrome.management.onInstalled.addListener(e => {
  if (VPN_IDS.includes(e.id)) vpnInstalledAt = Date.now();
  if (e.id === PIE || VPN_IDS.includes(e.id)) settled = false;
  if (e.id === PIE || VPN_IDS.includes(e.id)) applyExtensions(false);
});

// Pie's sign-in welcome and the VPNs' own install tabs are not wanted; only the blocker and the proxy are.
chrome.tabs.onUpdated.addListener((id, change) => {
  const url = change.url || '';
  const vpnPage = VPN_IDS.some(v => url.startsWith(`chrome-extension://${v}/`));
  // The VPN makers' welcome pages, only in the minute after an install, so a visit the user makes stays open.
  const welcome = Date.now() - vpnInstalledAt < 60000 && /^https:\/\/([\w-]+\.)?(touchvpn\.net|freevpnplanet\.com)\//.test(url);
  if (/^https:\/\/(www\.)?pie\.org\/welcome/.test(url) || welcome || (vpnPage && !connecting)) quiet(chrome.tabs.remove(id));
});

async function reportAudible() {
  const tabs = await chrome.tabs.query({ audible: true });
  post({ type: 'audible', on: tabs.length > 0 });
}
chrome.tabs.onRemoved.addListener(reportAudible);
chrome.tabs.onRemoved.addListener(id => { delete tabQueues[id]; darkHeld.delete(id); delete heard[id]; });
// A tab put to sleep comes back under a new id: what Cove knows about it moves along.
chrome.tabs.onReplaced.addListener(async (added, removed) => {
  const { ['scroll' + removed]: at } = await chrome.storage.session.get('scroll' + removed);
  if (at) { await chrome.storage.session.set({ ['scroll' + added]: at }); await chrome.storage.session.remove('scroll' + removed); }
  if (heard[removed]) heard[added] = heard[removed];
  if (shownSinceStart.has(removed)) shownSinceStart.add(added);
  delete heard[removed];
});

chrome.windows.onRemoved.addListener(() => setTimeout(async () => {
  if (!(await chrome.windows.getAll()).length) post({ type: 'lastWindowClosed' });
}, 400));

async function snapshot() {
  const windows = await chrome.windows.getAll({ populate: true });
  const extensions = await chrome.management.getAll();
  return {
    windows: windows.map(w => ({
      id: w.id, focused: w.focused, state: w.state, left: w.left, top: w.top, width: w.width, height: w.height, incognito: w.incognito, type: w.type,
      tabs: w.tabs.filter(t => !helperTabs.has(t.id)).map(t => ({ id: t.id, url: t.url || t.pendingUrl, title: t.title, muted: t.mutedInfo.muted, active: t.active, height: t.active ? t.height : 0 })),
    })),
    extensions: extensions.map(e => ({ id: e.id, name: e.name, enabled: e.enabled, install: e.installType })),
    incognitoAllowed: await chrome.extension.isAllowedIncognitoAccess(),
    proxy: { connected: vpnConnected },
    batteryPref: await new Promise(r => chrome.settingsPrivate.getPref('performance_tuning.battery_saver_mode.state', p => r(p?.value))),
  };
}

// ---------- actions from the shell ----------
async function activeTab() {
  const [t] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  return t;
}

// Reads, tab moves and bookmark edits never wait behind a slow switch. The browser keeps their order.
const FAST = new Set(['activate', 'sleep', 'sleepOthers', 'go', 'back', 'forward', 'reload', 'stop', 'history', 'newTab', 'close', 'open', 'test',
  'bookmark', 'unbookmark', 'newFolder', 'renameMark', 'removeMark', 'restoreMark', 'moveMark', 'mute', 'muteOthers', 'muteAll', 'silence', 'siteZoom', 'networkCheck']);
const actions = {
  activate: async m => {
    const t = await chrome.tabs.update(m.tab, { active: true });
    await quiet(chrome.windows.update(t.windowId, { focused: true }));
  },
  close: m => chrome.tabs.remove(m.tab),
  closeOthers: async m => {
    const t = await chrome.tabs.get(m.tab);
    const others = (await chrome.tabs.query({ windowId: t.windowId, pinned: false })).filter(o => o.id !== t.id);
    await chrome.tabs.remove(others.map(o => o.id));
  },
  newTab: m => chrome.tabs.create({ ...(m.window ? { windowId: m.window } : {}), ...(m.index != null ? { index: m.index } : {}) }),
  newWindow: m => chrome.windows.create({ incognito: !!m.incognito }),
  open: async m => {
    const w = await quiet(chrome.windows.getLastFocused({ windowTypes: ['normal'] }));
    return chrome.tabs.create({ url: m.url, ...(w ? { windowId: w.id } : {}) });
  },
  go: m => chrome.tabs.update(m.tab, { url: m.url }),
  back: m => chrome.tabs.goBack(m.tab),
  forward: m => chrome.tabs.goForward(m.tab),
  reload: m => chrome.tabs.reload(m.tab),
  stop: m => chrome.scripting.executeScript({ target: { tabId: m.tab }, func: () => window.stop() }),
  duplicate: m => chrome.tabs.duplicate(m.tab),
  pin: m => chrome.tabs.update(m.tab, { pinned: !!m.on }),
  mute: m => chrome.tabs.update(m.tab, { muted: !!m.on }),
  sleep: m => sleepTabs([m.tab]),
  sleepOthers: async m => {
    const t = await chrome.tabs.get(m.tab);
    await sleepTabs((await chrome.tabs.query({ windowId: t.windowId })).filter(o => o.id !== t.id && !o.active).map(o => o.id));
  },
  muteOthers: async m => {
    for (const t of await chrome.tabs.query({})) if (t.id !== m.tab && !helperTabs.has(t.id)) await quiet(chrome.tabs.update(t.id, { muted: true }));
  },
  // Mutes every tab; when all are muted already, unmutes them all.
  muteAll: async () => {
    const all = (await chrome.tabs.query({})).filter(t => !helperTabs.has(t.id));
    const on = all.some(t => !t.mutedInfo.muted);
    await Promise.all(all.map(t => quiet(chrome.tabs.update(t.id, { muted: on }))));
    toShell({ type: 'toast', text: on ? 'All tabs muted' : 'All tabs unmuted' });
  },
  // Panic: every tab silent at once, with no toast. Muting is not saved, so tabs come back as they were.
  silence: async () => {
    await Promise.all((await chrome.tabs.query({})).map(t => quiet(chrome.tabs.update(t.id, { muted: true }))));
  },
  site: m => setSite(m.host, m.key, m.value ?? null),
  siteReset: m => resetSite(m.host),
  siteZoom: m => zoomSite(m.tab, m.step),
  deleteHistory: m => deleteHistory(m.span),
  detach: m => chrome.windows.create({ tabId: m.tab }),
  groupTab: async m => {
    const used = (await chrome.tabGroups.query({})).length;
    const g = await chrome.tabs.group({ tabIds: [m.tab] });
    await chrome.tabGroups.update(g, { color: COLORS[used % COLORS.length] });
  },
  ungroupTab: m => chrome.tabs.ungroup([m.tab]),
  groupCollapse: m => chrome.tabGroups.update(m.group, { collapsed: !!m.collapsed }),
  groupUpdate: m => chrome.tabGroups.update(m.group, { ...(m.title != null ? { title: m.title } : {}), ...(m.color ? { color: m.color } : {}) }),
  ungroup: async m => chrome.tabs.ungroup((await chrome.tabs.query({ groupId: m.group })).map(t => t.id)),
  closeGroup: async m => chrome.tabs.remove((await chrome.tabs.query({ groupId: m.group })).map(t => t.id)),
  split: () => toggleSplit(),
  // Runs on its own and reports with 'netcheck' messages; the switches wait for it.
  networkCheck: m => { if (!checking) serial(() => networkCheck(!!m.full), 'vpn'); },
  group: () => toggleGroup(),
  collapse: () => toggleCollapse(),
  history: async m => {
    const items = await chrome.history.search({ text: m.q || '', maxResults: 40, startTime: 0 });
    toShell({ type: 'history', items: items.map(h => ({ url: h.url, title: h.title || '' })) });
  },
  bookmark: m => chrome.bookmarks.create({ parentId: m.parent || undefined, title: m.title || '', url: m.url }),
  unbookmark: async m => {
    for (const b of await chrome.bookmarks.search({ url: m.url })) await quiet(chrome.bookmarks.remove(b.id));
  },
  newFolder: m => chrome.bookmarks.create({ parentId: m.parent, title: m.title || 'New Folder' }),
  renameMark: m => chrome.bookmarks.update(m.id, { title: m.title }),
  removeMark: m => chrome.bookmarks.removeTree(m.id),
  restoreMark: m => restoreMark(m.tree, m.parent, m.index),
  moveMark: m => chrome.bookmarks.move(m.id, { parentId: m.parent, index: m.index }),
  setExtension: m => setExtension(m.which, !!m.on),
  enable: m => chrome.management.setEnabled(m.id, !!m.on),
  popup: m => chrome.windows.create({ url: m.url, type: 'popup', left: m.left, top: m.top, width: m.width, height: m.height, focused: true }),
  capture: m => capture(m),
  pip: m => popOut(m.tab),
  transcript: async m => quiet(chrome.tabs.sendMessage(m.tab || (await activeTab())?.id, { type: 'cove-transcript' })),
  clearData: m => clearData(m.what),
  // For the automated tests.
  test: m => runTest(m),
};

async function act(m) {
  const f = actions[m.do];
  if (!f) return;
  try { await f(m); } catch (e) {
    if (m.do === 'capture') toShell({ type: 'shot', error: 'The screenshot did not work on this page' });
    if (m.do === 'test') toLauncher({ type: 'test', answer: { error: String(e) } });
    else toLauncher({ type: 'actError', do: m.do, error: String(e?.message || e) });
  }
}

async function restoreMark(tree, parentId, index) {
  const made = await chrome.bookmarks.create({ parentId, index, title: tree.title, ...(tree.url ? { url: tree.url } : {}) });
  for (const [i, child] of (tree.children || []).entries()) await restoreMark(child, made.id, i);
}

// ---------- ad blocker and VPN ----------
/// The two switches turn the real extensions on and off. Neither is installed by policy, so both can be switched.
async function setExtension(which, on) {
  if (which === 'adblock') {
    await quiet(chrome.management.setEnabled(PIE, on));
    if (on) await quiet(pieCatchUp());
    const t = await activeTab();
    if (t && /^https?:/.test(t.url || '')) await quiet(chrome.tabs.reload(t.id));
  } else await useVpn(on ? vpn() : null);
  await pushExtensions();
}

/// Turns the given provider on and connects it, with every other VPN off; null turns them all off.
async function useVpn(want) {
  for (const id of [OLD_VPN, ...VPN_IDS]) if (id !== want?.id) await quiet(chrome.management.setEnabled(id, false));
  // Disabling an extension releases its proxy at once.
  setVpnConnected(false);
  if (!want) return false;
  await quiet(chrome.management.setEnabled(want.id, true));
  return ensureVpnConnected(want);
}

/// Each provider remembers that it was connected, so turning it back on usually reconnects by itself. Otherwise its
/// own connect button is pressed in a background tab (first-run consent first, if it asks). Chromium keeps other
/// extensions' pages closed to scripts, so the press goes through the debugger, which `--extensions-on-extension-urls`
/// allows. The press code is vpn-click.js, the same code scripts/vpnbench.mjs measured.
let vpnConnectLog = [];
async function ensureVpnConnected(v = vpn()) {
  // The VPN's own popup says whether it is connected; its connect button is pressed until it does.
  connecting = true;
  // What each round saw, for the tests (only the VPN's own button words, never page addresses).
  const log = vpnConnectLog = [];
  const tab = await chrome.tabs.create({ url: `chrome-extension://${v.id}/${v.popup}`, active: false });
  helperTabs.add(tab.id);
  const target = { tabId: tab.id };
  let attached = false, idle = 0, connected = false;
  try {
    for (let i = 0; i < 45 && !connected; i++) {
      await sleep(1000);
      if (!attached) {
        attached = await chrome.debugger.attach(target, '1.3').then(() => true, e => { log.push('attach: ' + e.message); return false; });
        // Laid out at the size of the toolbar popup it was made for: in a full width tab some VPNs show a side menu
        // over their connect screen.
        if (attached) {
          await quiet(chrome.debugger.sendCommand(target, 'Emulation.setDeviceMetricsOverride', { width: 360, height: 600, deviceScaleFactor: 1, mobile: false }));
          // Pages that pick their layout once at load need to load again at that size.
          await quiet(chrome.debugger.sendCommand(target, 'Page.reload', {}));
          continue;
        }
      }
      if (!attached) continue;
      // Words first; a button found by its class name only after a few rounds with nothing to press.
      const r = await quiet(chrome.debugger.sendCommand(target, 'Runtime.evaluate', { returnByValue: true, userGesture: true,
        expression: `(() => (document.body?.innerText || '').trim().length < 10 ? null
          : (${vpnShowsConnected})() ? { connected: true } : { pressed: (${connectClick})(${idle < 3}) })()` }));
      const v2 = r?.result?.value;
      log.push(r ? (r.exceptionDetails ? 'error: ' + r.exceptionDetails.text : JSON.stringify(v2 ?? null)) : 'no answer');
      if (!v2) continue;
      if (v2.connected) { connected = true; break; }
      if (v2.pressed) { idle = 0; continue; }
      // Nothing to press: for the tests, what the popup shows.
      if (idle === 0) {
        const d = await quiet(chrome.debugger.sendCommand(target, 'Runtime.evaluate', { returnByValue: true, expression:
          `[...document.querySelectorAll('button,[role=button],a,input,div,span')].filter(e => e.getBoundingClientRect().width && !e.children.length)
            .map(e => (e.innerText || e.value || '').trim().slice(0, 30)).filter(Boolean).slice(0, 25).join(' | ')` }));
        log.push('shows: ' + (d?.result?.value || ''));
      }
      idle++;
    }
  } finally {
    if (attached) await quiet(chrome.debugger.detach(target));
    connecting = false;
    helperTabs.delete(tab.id);
    // Its own tab, and any the VPN opened by itself meanwhile.
    const left = await quiet(chrome.tabs.query({ url: `chrome-extension://${v.id}/*` })) || [];
    await quiet(chrome.tabs.remove([...new Set([tab.id, ...left.map(t => t.id)])]));
  }
  setVpnConnected(connected);
  return connected;
}

/// The saved switch positions win at every start, so a change survives a restart.
function applyExtensions(start) {
  const adblock = serial(async () => {
    if (typeof settings.adblock !== 'boolean') return;
    const e = await quiet(chrome.management.get(PIE));
    if (e && e.enabled !== settings.adblock) await setExtension('adblock', settings.adblock);
    await pushExtensions();
  }, 'adblock');
  const vpnLine = serial(async () => {
    if (typeof settings.vpn !== 'boolean') return;
    const all = await chrome.management.getAll();
    const enabled = id => !!all.find(x => x.id === id)?.enabled;
    const others = [OLD_VPN, ...VPN_IDS].filter(id => id !== vpn().id && enabled(id));
    const have = all.some(x => x.id === vpn().id);
    if (have && (enabled(vpn().id) !== settings.vpn || others.length)) await setExtension('vpn', settings.vpn);
    else if (have && settings.vpn && start) await quiet(ensureVpnConnected());
    await pushExtensions();
  }, 'vpn');
  // Both switches now match the saved settings.
  Promise.all([adblock, vpnLine]).then(() => {
    if (typeof settings.vpn === 'boolean' && typeof settings.adblock === 'boolean') { settled = true; pushExtensions(); }
  });
}

// ---------- network check ----------
// Settings, Extensions, Network check: the same measurements as scripts/vpnbench.mjs, from inside Cove. Only the test
// downloads and the test pages leave the Mac; the results stay in memory and in Settings.
const CHECK_SITES = ['https://www.google.com/', 'https://en.wikipedia.org/wiki/Main_Page', 'https://www.amazon.com/',
  'https://www.youtube.com/', 'https://www.reddit.com/', 'https://www.bing.com/', 'https://www.apple.com/', 'https://github.com/',
  'https://www.nytimes.com/', 'https://www.microsoft.com/'];
let checking = false;

async function networkCheck(full) {
  checking = true;
  // The switches move during the check; the launcher must not save those positions.
  settled = false;
  const began = Date.now();
  const before = { adblock: !!(await quiet(chrome.management.get(PIE)))?.enabled, vpn: !!settings.vpn };
  // Full: the 10 sites, also with both switches on. Quick: 3 sites, each switch on its own.
  const sites = full ? CHECK_SITES : CHECK_SITES.slice(0, 3);
  const cases = [{ name: 'Direct', adblock: false, vpn: null }, { name: 'Ad blocker', adblock: true, vpn: null },
    ...Object.values(VPNS).map(v => ({ name: v.name, adblock: false, vpn: v })),
    ...(full ? [{ name: `Both (${vpn().name})`, adblock: true, vpn: vpn() }] : [])];
  const rows = [];
  try {
    for (const c of cases) {
      toShell({ type: 'netcheck', running: true, step: c.name, rows });
      await quiet(chrome.management.setEnabled(PIE, c.adblock));
      const connected = await useVpn(c.vpn);
      const row = { name: c.name, ...(c.vpn && !connected ? { failed: sites.length, note: 'did not connect' } : await measureNetwork(sites)) };
      rows.push(row);
    }
  } finally {
    await quiet(chrome.management.setEnabled(PIE, before.adblock));
    await quiet(useVpn(before.vpn ? vpn() : null));
    // The test pages are not the user's: their visits since the check began go from history.
    await quiet(chrome.history.deleteRange({ startTime: began, endTime: Date.now() }));
    checking = false;
    settled = true;
    await pushExtensions();
  }
  const result = { type: 'netcheck', running: false, rows, summary: slowestSentence(rows) };
  toShell(result);
  // Its own type, so a test waiting for the result is not answered by a progress message.
  toLauncher({ ...result, type: 'netcheckResult' });
  return result;
}

/// Latency (5 tiny requests), download speed (up to 10 MB or 8 s), then each site in a background tab:
/// DNS lookup, time to first byte and full load, from the page's own navigation timing.
async function measureNetwork(sites) {
  const r = {};
  const base = 'https://speed.cloudflare.com/__down?bytes=';
  const lat = [];
  for (let i = 0; i < 6; i++) {
    const t = performance.now();
    if (await quiet(fetch(base + '0&r=' + Math.random(), { cache: 'no-store' }).then(x => x.arrayBuffer()))) lat.push(performance.now() - t);
  }
  lat.shift();
  lat.sort((a, b) => a - b);
  r.latency = lat.length ? Math.round(lat[lat.length >> 1]) : null;
  r.mbps = await quiet((async () => {
    const t = performance.now();
    let n = 0;
    const rd = (await fetch(base + '10000000&r=' + Math.random(), { cache: 'no-store' })).body.getReader();
    while (performance.now() - t < 8000) { const { done, value } = await rd.read(); if (done) break; n += value.length; }
    rd.cancel().catch(() => {});
    return +(n * 8 / ((performance.now() - t) / 1000) / 1e6).toFixed(1);
  })()) ?? null;
  const tab = await chrome.tabs.create({ url: 'about:blank', active: false });
  helperTabs.add(tab.id);
  await quiet(chrome.tabs.update(tab.id, { muted: true }));
  r.sites = [];
  try {
    for (const url of sites) r.sites.push(await pageTiming(tab.id, url));
  } finally {
    helperTabs.delete(tab.id);
    await quiet(chrome.tabs.remove(tab.id));
  }
  const ok = r.sites.filter(x => x.load != null);
  const median = k => { const v = ok.map(x => x[k]).filter(x => x != null).sort((a, b) => a - b); return v.length ? v[v.length >> 1] : null; };
  Object.assign(r, { dns: median('dns'), ttfb: median('ttfb'), load: median('load'), failed: r.sites.length - ok.length });
  r.sites = r.sites.map((x, i) => ({ site: new URL(sites[i]).hostname, ...x }));
  return r;
}

async function pageTiming(tabId, url) {
  await quiet(chrome.tabs.update(tabId, { url }));
  for (let i = 0; i < 100; i++) {
    await sleep(200);
    const t = await quiet(chrome.tabs.get(tabId));
    if (t?.status === 'complete' && (t.url || '').startsWith('http')) break;
  }
  const [res] = await quiet(chrome.scripting.executeScript({ target: { tabId }, func: () => {
    const e = performance.getEntriesByType('navigation')[0];
    return e && { dns: Math.round(e.domainLookupEnd - e.domainLookupStart), ttfb: Math.round(e.responseStart), load: Math.round(e.loadEventEnd || performance.now()), protocol: e.nextHopProtocol };
  } })) || [];
  return res?.result || { load: null };
}

/// One plain sentence naming the slowest setting, by median page load.
function slowestSentence(rows) {
  const ok = rows.filter(r => r.load != null);
  const direct = rows.find(r => r.name === 'Direct');
  const broken = rows.filter(r => r.load == null);
  if (!ok.length) return 'No test page loaded. Check the Wi-Fi or network connection.';
  const slow = ok.reduce((a, b) => (b.load > a.load ? b : a));
  const sec = ms => (ms / 1000).toFixed(1) + ' s';
  let text = slow.name === 'Direct' || !direct?.load
    ? `Pages load in about ${sec(slow.load)}; no setting slows them down.`
    : `${slow.name} is the slowest setting: pages take about ${sec(slow.load)}, against ${sec(direct.load)} with everything off.`;
  if (broken.length) text += ` ${broken.map(r => r.name).join(' and ')} did not work.`;
  return text;
}

// ---------- screenshots and video ----------
async function capture(m) {
  const tab = m.tab ? await chrome.tabs.get(m.tab) : await activeTab();
  if (!tab) throw new Error('no tab');
  if (m.mode !== 'full') {
    const data = await chrome.tabs.captureVisibleTab(tab.windowId, { format: 'png' });
    return toShell({ type: 'shot', data, mode: m.mode });
  }
  await withDebugger(tab.id, async send => {
    const metrics = await send('Page.getLayoutMetrics');
    const size = metrics.cssContentSize || metrics.contentSize;
    const width = Math.ceil(size.width), height = Math.min(Math.ceil(size.height), 16384);
    const shot = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width, height, scale: 1 } });
    toShell({ type: 'shot', data: 'data:image/png;base64,' + shot.data, mode: 'full', width, height });
  });
}

/// The debugger can run the page call with a user gesture, which Picture in Picture needs.
async function popOut(tabId) {
  const tab = tabId ? await chrome.tabs.get(tabId) : await activeTab();
  if (!tab || !/^https?:/.test(tab.url || '')) return;
  await withDebugger(tab.id, send => send('Runtime.evaluate', {
      userGesture: true, awaitPromise: true, expression: `(async () => {
        if (document.pictureInPictureElement) return document.exitPictureInPicture();
        const all = [...document.querySelectorAll('video')].filter(v => v.readyState > 0 && !v.disablePictureInPicture);
        const area = v => { const r = v.getBoundingClientRect(); return r.width * r.height; };
        const v = all.sort((a, b) => (!b.paused - !a.paused) || area(b) - area(a))[0];
        if (v) await v.requestPictureInPicture();
      })()`,
  }));
}

// ---------- after an upgrade ----------
/// Cove 1.4 had a lunch mode that muted tabs and held back notifications and the download bubble. A lock during
/// lunch left that state behind; the first start of a newer Cove puts it back, then forgets it.
async function tidyAfterRestart() {
  const { lunch } = await chrome.storage.local.get('lunch');
  await chrome.storage.local.remove(['lunch', 'lunchURL', 'split']);
  if (!lunch) return;
  await quiet(chrome.contentSettings.notifications.clear({}));
  await quiet(chrome.downloads.setUiOptions({ enabled: true }));
  const tabs = await chrome.tabs.query({});
  const keep = new Set(tabs.filter(t => sites[hostname(t.url || '')]?.mute).map(t => t.id));
  await Promise.all((lunch.muted || []).filter(id => !keep.has(id)).map(id => quiet(chrome.tabs.update(id, { muted: false }))));
}

// ---------- privacy ----------
async function clearData(what) {
  const site = { cookies: true, localStorage: true, indexedDB: true, cacheStorage: true, serviceWorkers: true, fileSystems: true, webSQL: true };
  const pick = {
    history: { history: true, downloads: true },
    cookies: site,
    cache: { cache: true, cacheStorage: true },
    all: { ...site, history: true, downloads: true, cache: true, formData: true, passwords: true },
  }[what];
  if (!pick) return;
  await chrome.browsingData.remove({ since: 0 }, pick);
  // The saved sites list names visited sites, so Everything clears it too.
  if (what === 'all') { for (const h of Object.keys(sites)) await quiet(resetSite(h)); }
  if (pick.history) post({ type: 'compact' });
  toShell({ type: 'toast', text: 'Cleared' });
}

// ---------- first run ----------
// Tabs that opened before this extension had loaded show Chromium's own new tab page.
async function replaceEarlyTabs() {
  if ((await chrome.storage.session.get('replaced')).replaced) return;
  await chrome.storage.session.set({ replaced: true });
  const early = (await chrome.tabs.query({})).filter(t => /^chrome:\/\/newtab/.test(t.pendingUrl || t.url));
  await Promise.all(early.map(t => quiet(chrome.tabs.update(t.id, { url: 'chrome://newtab/' }))));
}

async function firstRun() {
  chrome.windows.getLastFocused().then(w => chrome.windows.update(w.id, { state: 'maximized' })).catch(() => {});
  setTimeout(async () => {
    const have = new Set((await chrome.management.getAll()).map(e => e.id));
    for (const id of [PIE, ...VPN_IDS]) {
      if (!have.has(id)) chrome.tabs.create({ url: 'https://chromewebstore.google.com/detail/' + id });
    }
  }, 120000);
}

// ---------- split screen ----------
async function toggleSplit() {
  const { split } = await chrome.storage.local.get('split');
  if (split) {
    await chrome.storage.local.remove('split');
    const right = await chrome.windows.get(split.right, { populate: true }).catch(() => null);
    const left = await chrome.windows.get(split.left).catch(() => null);
    if (left && right) {
      const keep = right.tabs.filter(t => !/^chrome:\/\/newtab/.test(t.url || t.pendingUrl));
      if (keep.length) await chrome.tabs.move(keep.map(t => t.id), { windowId: left.id, index: -1 });
      if (keep.length < right.tabs.length) await quiet(chrome.windows.remove(right.id));
    }
    if (left) {
      const { state, ...bounds } = split.before;
      await quiet(chrome.windows.update(left.id, bounds));
      if (state !== 'normal') await quiet(chrome.windows.update(left.id, { state }));
      await quiet(chrome.windows.update(left.id, { focused: true }));
    }
    if (left || right) return;
  }
  const w = await chrome.windows.getLastFocused({ windowTypes: ['normal'] });
  const displays = await chrome.system.display.getInfo();
  const cx = w.left + w.width / 2, cy = w.top + w.height / 2;
  const { workArea: a } = displays.find(({ bounds: b }) =>
    cx >= b.left && cx < b.left + b.width && cy >= b.top && cy < b.top + b.height) || displays[0];
  const half = Math.floor(a.width / 2);
  const before = { left: w.left, top: w.top, width: w.width, height: w.height, state: w.state };
  if (w.state !== 'normal') await chrome.windows.update(w.id, { state: 'normal' });
  await chrome.windows.update(w.id, { left: a.left, top: a.top, width: half, height: a.height });
  const right = await chrome.windows.create({
    left: a.left + half, top: a.top, width: a.width - half, height: a.height, incognito: w.incognito,
  });
  await chrome.storage.local.set({ split: { left: w.id, right: right.id, before } });
}

// ---------- battery saver ----------
const SAVER = [{
  id: 'saver', js: ['saver.js'], css: ['saver.css'], matches: ['<all_urls>'],
  allFrames: true, runAt: 'document_start', world: 'MAIN',
}];
async function setBattery(on) {
  const { battery = false } = await chrome.storage.local.get('battery');
  await chrome.storage.local.set({ battery: on });
  // 3 = Energy Saver always on, 0 = off (Chromium's own default would switch it on at low charge).
  await pref('performance_tuning.battery_saver_mode.state', on ? 3 : 0);
  // Battery saver now only shortens the sleep timer (to 2 minutes); the old alarm of 1.3 goes.
  await chrome.alarms.clear('discard');
  const registered = (await chrome.scripting.getRegisteredContentScripts({ ids: ['saver'] })).length > 0;
  if (on && !registered) await chrome.scripting.registerContentScripts(SAVER);
  if (!on && registered) await chrome.scripting.unregisterContentScripts({ ids: ['saver'] });
  if (on === battery) return;
  for (const tab of await chrome.tabs.query({ url: ['http://*/*', 'https://*/*'], discarded: false })) {
    const target = { tabId: tab.id, allFrames: true };
    if (on) {
      quiet(chrome.scripting.executeScript({ target, files: ['saver.js'], world: 'MAIN' }));
      quiet(chrome.scripting.insertCSS({ target, files: ['saver.css'] }));
    } else {
      quiet(chrome.scripting.executeScript({ target, world: 'MAIN', func: () => window.dispatchEvent(new Event('cove-saver-off')) }));
      quiet(chrome.scripting.removeCSS({ target, files: ['saver.css'] }));
    }
  }
}
chrome.alarms.onAlarm.addListener(async alarm => {
  if (alarm.name === 'history') return quiet(sweepHistory());
  if (alarm.name === 'sleep') return quiet(sleepSweep());
});

// ---------- sleeping tabs ----------
// When each tab last played sound, so a paused video does not fall asleep at once.
const heard = {};
const shownSinceStart = new Set();
chrome.tabs.onActivated.addListener(i => shownSinceStart.add(i.tabId));
// A sleeping tab wakes the moment it is shown; the engine does not always reload it on its own.
chrome.tabs.onActivated.addListener(async i => {
  const t = await chrome.tabs.get(i.tabId).catch(() => null);
  if (t?.discarded) quiet(chrome.tabs.reload(t.id));
});

/// Puts one tab to sleep, keeping where it was scrolled to (the engine reloads a woken tab from the top).
async function rest(id) {
  const at = await chrome.scripting.executeScript({ target: { tabId: id }, func: () => [scrollX, scrollY] }).then(r => r[0]?.result, () => null);
  const t = await quiet(chrome.tabs.discard(id));
  if (t && at && (at[0] || at[1])) await chrome.storage.session.set({ ['scroll' + t.id]: at });
  return t;
}
chrome.tabs.onUpdated.addListener(async (id, change) => {
  if (change.status !== 'complete') return;
  const key = 'scroll' + id, { [key]: at } = await chrome.storage.session.get(key);
  if (!at) return;
  await chrome.storage.session.remove(key);
  quiet(chrome.scripting.executeScript({ target: { tabId: id }, func: (x, y) => scrollTo(x, y), args: at }));
});

/// Puts unused tabs to sleep (chrome.tabs.discard). Returns why each tab stayed awake, for the tests.
/// wait overrides the setting, in ms.
async function sleepSweep(wait) {
  const mins = CoveSleep.minutes(settings);
  const downloads = (await chrome.downloads.search({ state: 'in_progress' })).map(d => hostname(d.referrer || d.url || ''));
  const ctx = {
    now: Date.now(), heard, keepPinned: settings.keepPinnedAwake !== false,
    wait: wait ?? (mins > 0 ? mins * 60000 : null),
    siteAwake: url => sites[hostname(url)]?.awake === true,
    downloading: url => downloads.includes(hostname(url)),
  };
  const report = {};
  // Every page is asked at once, so a sweep over many tabs takes as long as the slowest answer (at most 3 s).
  await Promise.all((await chrome.tabs.query({})).filter(t => !helperTabs.has(t.id)).map(async t => {
    let why = CoveSleep.keepAwake(t, ctx);
    if (!why) why = await busy(t.id);
    if (!why && !(await rest(t.id))) why = 'refused';
    report[t.id] = why || 'asleep now';
  }));
  return report;
}

/// What the page itself says: unsent text, an upload, picture in picture or playing video. A page that does not
/// answer in time stays awake, since nothing can be known about it.
async function busy(tabId) {
  const run = chrome.scripting.executeScript({ target: { tabId, allFrames: true }, func: CoveSleep.pageBusy })
    .then(r => r.map(f => f.result).find(Boolean) || '', () => 'cannot check');
  return Promise.race([run, sleep(3000).then(() => 'no answer')]);
}

/// Sleep Tab and Sleep Other Tabs. The tab in front cannot sleep, so its neighbour comes to the front first.
async function sleepTabs(ids) {
  let n = 0;
  for (const id of ids) {
    const t = await quiet(chrome.tabs.get(id));
    if (!t || t.discarded || helperTabs.has(id)) continue;
    if (t.active) {
      const all = await chrome.tabs.query({ windowId: t.windowId });
      const next = all.find(o => o.index === t.index + 1) || all.find(o => o.index === t.index - 1);
      if (!next) { toShell({ type: 'toast', text: 'The only tab in a window cannot sleep' }); continue; }
      await chrome.tabs.update(next.id, { active: true });
    }
    if (await rest(id)) n++;
  }
  if (n) toShell({ type: 'toast', text: n === 1 ? 'Tab asleep' : `${n} tabs asleep` });
}

/// After an unlock the engine brings every tab back; only the one in front of each window loads now.
/// Once per engine start: session storage ends with the engine.
async function restoreAsleep() {
  const { restored } = await chrome.storage.session.get('restored');
  if (restored) return;
  await chrome.storage.session.set({ restored: true });
  const once = async () => {
    for (const t of await chrome.tabs.query({ active: false, discarded: false })) {
      if (helperTabs.has(t.id) || !/^https?:/.test(t.url || t.pendingUrl || '')) continue;
      // The engine briefly puts tabs in front while it rebuilds windows; a tab really used since then keeps what was typed in it.
      if (shownSinceStart.has(t.id) && await busy(t.id)) continue;
      quiet(chrome.tabs.discard(t.id));
    }
  };
  await once();
  // The engine may still be bringing windows back: a tab that arrives in the first 20 s sleeps before it loads.
  const arriving = (id, info, t) => {
    if (info.status === 'loading' && !t.active && !t.discarded && !shownSinceStart.has(id) && !helperTabs.has(id)
        && /^https?:/.test(t.url || t.pendingUrl || '')) quiet(chrome.tabs.discard(id));
  };
  chrome.tabs.onUpdated.addListener(arriving);
  setTimeout(() => chrome.tabs.onUpdated.removeListener(arriving), 20000);
  for (const ms of [1000, 3000, 6000, 12000, 20000]) setTimeout(once, ms);
}

// ---------- tab groups ----------
const COLORS = ['blue', 'cyan', 'purple', 'green', 'yellow', 'orange', 'pink', 'red'];
async function toggleGroup() {
  const tabs = await chrome.tabs.query({ highlighted: true, lastFocusedWindow: true });
  if (!tabs.length) return;
  const ids = tabs.map(t => t.id);
  if (tabs.every(t => t.groupId !== -1)) return chrome.tabs.ungroup(ids);
  const used = (await chrome.tabGroups.query({})).length;
  const groupId = await chrome.tabs.group({ tabIds: ids, createProperties: { windowId: tabs[0].windowId } });
  await chrome.tabGroups.update(groupId, { color: COLORS[used % COLORS.length] });
}
async function toggleCollapse() {
  const t = await activeTab();
  if (!t) return;
  const groups = await chrome.tabGroups.query({ windowId: t.windowId });
  const group = groups.find(g => g.id === t.groupId) || groups.find(g => g.collapsed) || groups[0];
  if (group) await chrome.tabGroups.update(group.id, { collapsed: !group.collapsed });
}

// ---------- pages ----------
const sponsorCache = new Map();
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (m.type === 'fullscreen' && sender.tab) toShell({ type: 'fullscreenContent', window: sender.tab.windowId, on: !!m.on });
  else if (m.type === 'sponsor') { sponsorSegments(m.id).then(reply, () => reply([])); return true; }
  else if (m.type === 'toast') toShell({ type: 'toast', text: String(m.text || '').slice(0, 80) });
});

/// SponsorBlock gets only the first four characters of the video's SHA-256, so it never learns which video plays.
async function sponsorSegments(id) {
  if (!/^[\w-]{11}$/.test(id)) return [];
  if (sponsorCache.has(id)) return sponsorCache.get(id);
  const hash = [...new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(id)))]
    .map(b => b.toString(16).padStart(2, '0')).join('');
  const r = await fetch(`https://sponsor.ajay.app/api/skipSegments/${hash.slice(0, 4)}?categories=${encodeURIComponent('["sponsor"]')}`,
    { credentials: 'omit', cache: 'no-store' });
  const list = r.ok ? await r.json() : [];
  const segments = (list.find(v => v.videoID === id)?.segments || [])
    .filter(s => s.category === 'sponsor' && (s.actionType || 'skip') === 'skip').map(s => s.segment);
  sponsorCache.set(id, segments);
  return segments;
}

// ---------- tests ----------
async function runTest(m) {
  const reply = answer => toLauncher({ type: 'test', answer });
  if (m.what === 'ext') return reply(await pushExtensions());
  if (m.what === 'trace') {
    const r = await fetch('https://www.cloudflare.com/cdn-cgi/trace', { cache: 'no-store' }).then(r => r.text()).catch(e => 'error ' + e);
    return reply({ connectLog: vpnConnectLog, loc: (r.match(/loc=(\w+)/) || [])[1] || '', ip: (r.match(/ip=(\S+)/) || [])[1] || '', proxy: await proxyTaken() });
  }
  if (m.what === 'pie') {
    // Pie's own view of its rules, read inside its worker. Test only.
    const t = (await chrome.debugger.getTargets()).find(t => t.url.startsWith(`chrome-extension://${PIE}/`) && /background/.test(t.url));
    if (!t) return reply({ error: 'no Pie worker' });
    const target = { targetId: t.id };
    await chrome.debugger.attach(target, '1.3');
    try {
      const r = await chrome.debugger.sendCommand(target, 'Runtime.evaluate', { awaitPromise: true, returnByValue: true, expression:
        `Promise.all([chrome.declarativeNetRequest.getEnabledRulesets(), chrome.declarativeNetRequest.getAvailableStaticRuleCount(),
          chrome.declarativeNetRequest.getDynamicRules(), chrome.storage.local.get(null)])
          .then(async ([sets, left, dyn, s]) => ({ sets, left, dynamic: dyn.length,
            wide: dyn.filter(r => /allow/i.test(r.action.type) && !(r.condition.initiatorDomains || r.condition.domains || r.condition.requestDomains)).slice(0, 5),
            ours: dyn.filter(r => JSON.stringify(r.condition).match(/example|localhost/)).slice(0, 5),
            matched: await chrome.declarativeNetRequest.getMatchedRules({}).then(m => m.rulesMatchedInfo.length, e => String(e)),
            perms: await chrome.permissions.getAll(),
            other: Object.keys(s).filter(k => /other|ext|pause/i.test(k)),
            paused: Object.keys(s.adblockSettings?.value?.pausedDomains || {}).filter(d => /example|localhost/.test(d)) }))` });
      return reply(r.result?.value ?? r.exceptionDetails);
    } finally { await quiet(chrome.debugger.detach(target)); }
  }
  if (m.what === 'marks') { const [root] = await chrome.bookmarks.getTree(); return reply(markTree(root)); }
  if (m.what === 'storage') return reply(await chrome.storage.local.get(m.keys || null));
  if (m.what === 'notifications') return reply(await chrome.contentSettings.notifications.get({ primaryUrl: 'https://example.com/' }));
  if (m.what === 'eval') {
    // Runs an expression in a tab through the debugger, which page rules cannot block.
    const t = m.tab ? { id: m.tab } : await activeTab();
    const r = await withDebugger(t.id, send => send('Runtime.evaluate', { expression: m.code, awaitPromise: true, returnByValue: true, userGesture: true }));
    return reply(r.result?.value ?? r.exceptionDetails?.text ?? null);
  }
  if (m.what === 'adprobe') {
    // Runs page code and reports each request it made: where it ended up, or why it failed. Test only.
    const seen = {};
    const on = (src, method, p) => {
      if (src.tabId !== m.tab) return;
      const r = seen[p.requestId] ||= {};
      if (method === 'Network.requestWillBeSent') r.url ||= p.request.url;
      else if (method === 'Network.responseReceived') r.final = p.response.url;
      else if (method === 'Network.loadingFailed') r.failed = p.blockedReason || p.errorText;
    };
    chrome.debugger.onEvent.addListener(on);
    try {
      await withDebugger(m.tab, async send => {
        await send('Network.enable', {});
        await send('Network.setCacheDisabled', { cacheDisabled: true });
        try {
          await send('Runtime.evaluate', { expression: m.code, awaitPromise: true });
          await sleep(500);
        } finally { await quiet(send('Network.disable', {})); }
      });
      return reply(Object.values(seen).filter(r => r.url));
    } finally { chrome.debugger.onEvent.removeListener(on); }
  }
  if (m.what === 'downloads') {
    const items = await chrome.downloads.search({});
    return reply(items.map(d => ({ file: d.filename, url: d.url, state: d.state, error: d.error || '', danger: d.danger, paused: d.paused,
      bytes: d.bytesReceived, total: d.totalBytes, mime: d.mime, exists: d.exists })));
  }
  if (m.what === 'sites') return reply({ sites, stored: (await chrome.storage.local.get('sites')).sites || {}, dark: [...darkHeld], engineDark, lastPieError });
  if (m.what === 'pieSettings') return reply(await pieQueued(async () => { try { return await pieSend('adblock:action:getSettings') ?? 'no answer'; } finally { await pieDone(); } }));
  if (m.what === 'zoom') return reply(await chrome.tabs.getZoom(m.tab));
  if (m.what === 'shotTab') {
    const t = await chrome.tabs.get(m.tab);
    return reply(await chrome.tabs.captureVisibleTab(t.windowId, { format: 'jpeg', quality: 90 }));
  }
  if (m.what === 'addHistory') { for (const url of m.urls) await chrome.history.addUrl({ url }); return reply(true); }
  if (m.what === 'historyUrls') return reply((await chrome.history.search({ text: '', startTime: 0, maxResults: 5000 })).map(h => h.url));
  if (m.what === 'sweep') { await sweepHistory(); return reply(true); }
  if (m.what === 'tabs') {
    const tabs = await chrome.tabs.query({});
    return reply(tabs.map(t => ({ id: t.id, url: t.url || t.pendingUrl, active: t.active, windowId: t.windowId, muted: t.mutedInfo.muted, audible: !!t.audible,
      asleep: !!t.discarded, title: t.title || '', icon: !!t.favIconUrl, groupId: t.groupId, pinned: t.pinned, index: t.index })));
  }
  if (m.what === 'sleepSweep') return reply(await sleepSweep(m.wait ?? 0));
  if (m.what === 'busy') return reply(await busy(m.tab));
  if (m.what === 'group') { const g = await chrome.tabs.group({ tabIds: m.tabs }); await chrome.tabGroups.update(g, { color: m.color || 'green' }); return reply(g); }
  if (m.what === 'window') {
    // One tab first, then the rest without waiting, so a window of many tabs answers at once.
    const w = await chrome.windows.create({ url: m.urls[0], focused: false });
    for (const url of m.urls.slice(1)) quiet(chrome.tabs.create({ windowId: w.id, url, active: false }));
    return reply(w.id);
  }
  if (m.what === 'focus') { await chrome.windows.update(m.window, { focused: true }); return reply(true); }
  if (m.what === 'closeWindow') { await chrome.windows.remove(m.window); return reply(true); }
  // The visual audit: Cove's new tab page checks its own layout; windows are set to each size in turn.
  if (m.what === 'layout') return reply(await chrome.runtime.sendMessage({ type: 'cove-layout' }).catch(e => ({ error: String(e) })));
  if (m.what === 'resize') {
    const all = (await chrome.windows.getAll()).filter(w => w.type === 'normal');
    for (const w of all) await chrome.windows.update(w.id, { state: 'normal', left: m.left ?? 40, top: m.top ?? 40, width: m.width, height: m.height });
    return reply(all.length);
  }
}

// ---------- one debugger session per tab ----------
/// Dark mode exceptions keep a session open on their tab; screenshots, video pop out and tests borrow it,
/// or open a short one of their own. Steps on one tab run in order, so two never attach at once.
const darkHeld = new Map();
const tabQueues = {};
function onTab(id, fn) {
  const run = (tabQueues[id] || Promise.resolve()).then(fn);
  tabQueues[id] = run.catch(() => {});
  return run;
}
function withDebugger(tabId, fn) {
  return onTab(tabId, async () => {
    const target = { tabId };
    const held = darkHeld.has(tabId);
    if (!held) await chrome.debugger.attach(target, '1.3');
    try { return await fn((method, params = {}) => chrome.debugger.sendCommand(target, method, params)); }
    finally { if (!held) await quiet(chrome.debugger.detach(target)); }
  });
}
chrome.debugger.onDetach.addListener(src => { if (src.tabId) darkHeld.delete(src.tabId); });

// ---------- dark websites ----------
/// The engine darkens every page when it started with dark mode on. A tab whose site wants the other way
/// gets the page's own override through the debugger: Chromium's auto dark mode switched for that tab, and
/// the matching prefers-color-scheme so sites with a real dark theme show it.
const wantDark = h => typeof sites[h]?.dark === 'boolean' ? sites[h].dark : settings.darkPages !== false;
function syncDark(tab) {
  const h = hostname(tab.pendingUrl || tab.url || '');
  const want = h ? wantDark(h) : engineDark;
  if (want === engineDark && !darkHeld.has(tab.id)) return Promise.resolve();
  return onTab(tab.id, async () => {
    const target = { tabId: tab.id };
    if (want === engineDark) {
      darkHeld.delete(tab.id);
      return quiet(chrome.debugger.detach(target));
    }
    if (darkHeld.get(tab.id) === want) return;
    if (!darkHeld.has(tab.id)) await chrome.debugger.attach(target, '1.3');
    darkHeld.set(tab.id, want);
    await chrome.debugger.sendCommand(target, 'Emulation.setAutoDarkModeOverride', { enabled: want });
    await chrome.debugger.sendCommand(target, 'Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: want ? 'dark' : 'light' }] });
  }).catch(() => {});
}
async function syncAllDark(h) {
  for (const t of await chrome.tabs.query({ url: ['http://*/*', 'https://*/*'] })) {
    if (!h || hostname(t.url || t.pendingUrl || '') === h) syncDark(t);
  }
}

// ---------- per-site settings ----------
const ZOOMS = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5];
const SITE_KEYS = ['zoom', 'mute', 'adblock', 'dark', 'awake'];

/// A tab arrived at a page: apply what its site wants.
function siteArrived(tab) {
  if (!tab || helperTabs.has(tab.id)) return;
  syncDark(tab);
  const h = hostname(tab.pendingUrl || tab.url || '');
  if (h && sites[h]?.mute && !tab.mutedInfo?.muted) quiet(chrome.tabs.update(tab.id, { muted: true }));
}

async function tabsOf(h) {
  return (await chrome.tabs.query({ url: ['http://*/*', 'https://*/*'] })).filter(t => !helperTabs.has(t.id) && hostname(t.url || t.pendingUrl || '') === h);
}

async function setSite(h, key, value) {
  if (!h || !SITE_KEYS.includes(key) || (value !== null && typeof value !== (key === 'zoom' ? 'number' : 'boolean'))) throw new Error('bad site setting');
  const s = { ...(sites[h] || {}) };
  if (value === null) delete s[key]; else s[key] = value;
  if (Object.keys(s).length) sites[h] = s; else delete sites[h];
  await saveSites();
  await applySite(h, key);
}

async function saveSites() {
  await chrome.storage.local.set({ sites });
  pushSites();
}

async function applySite(h, key) {
  const tabs = await tabsOf(h);
  if (key === 'mute') {
    const on = !!sites[h]?.mute;
    for (const t of tabs) await quiet(chrome.tabs.update(t.id, { muted: on }));
  } else if (key === 'dark') await syncAllDark(h);
  else if (key === 'zoom') {
    const z = sites[h]?.zoom;
    if (z == null) await addZoomReset(h);
    for (const t of tabs) await quiet(chrome.tabs.setZoom(t.id, z || 0));
  } else if (key === 'adblock') {
    await pieSet(h, sites[h]?.adblock === false);
    for (const t of tabs) await quiet(chrome.tabs.reload(t.id));
  }
}

async function resetSite(h) {
  const before = sites[h] || {};
  delete sites[h];
  await saveSites();
  for (const key of Object.keys(before)) await applySite(h, key);
}

/// Steps through the engine's zoom levels; 0 goes back to 100%. The engine remembers zoom per site too.
async function zoomSite(tabId, step) {
  const now = await chrome.tabs.getZoom(tabId);
  let next = 1;
  if (step > 0) next = ZOOMS.find(z => z > now + 0.001) ?? ZOOMS.at(-1);
  else if (step < 0) next = [...ZOOMS].reverse().find(z => z < now - 0.001) ?? ZOOMS[0];
  await chrome.tabs.setZoom(tabId, next);
}

// Zoom set in any way (Command +, the site popover) is saved for the site. A site whose zoom was reset while
// none of its tabs was open still has the engine's old level; the next visit puts it back to 100%.
chrome.tabs.onZoomChange.addListener(async z => {
  const t = await quiet(chrome.tabs.get(z.tabId));
  const h = t && !t.incognito && !helperTabs.has(t.id) ? hostname(t.url || '') : '';
  if (!h) return;
  const want = Math.abs(z.newZoomFactor - 1) < 0.001 ? null : Math.round(z.newZoomFactor * 100) / 100;
  const { zoomReset = [] } = await chrome.storage.local.get('zoomReset');
  if (zoomReset.includes(h)) {
    // The engine's old level, applied as the page opened: back to 100%. That change lands here again as 100%.
    if (want !== null && sites[h]?.zoom == null) return quiet(chrome.tabs.setZoom(t.id, 0));
    await chrome.storage.local.set({ zoomReset: zoomReset.filter(x => x !== h) });
  }
  if ((sites[h]?.zoom ?? null) === want) return;
  const s = { ...(sites[h] || {}) };
  if (want === null) delete s.zoom; else s.zoom = want;
  if (Object.keys(s).length) sites[h] = s; else delete sites[h];
  await saveSites();
});
async function addZoomReset(h) {
  const { zoomReset = [] } = await chrome.storage.local.get('zoomReset');
  if (!zoomReset.includes(h)) await chrome.storage.local.set({ zoomReset: [...zoomReset, h] });
}

// ---------- per-site ad blocker: Pie's own pause ----------
/// Pie Adblock pauses a site from its popup with the message below: it adds its own allow rules for that site,
/// which beat its own blocking rules, and stops its page scripts there. Cove sends the same message from inside
/// one of Pie's own pages, opened in a hidden background tab. A second extension's rules could not do this.
/// Pie takes settings only from its own pages, the way its popover sends them; Cove asks from a hidden Pie popover page.
let piePage = null;
async function pieSend(name, payload = {}) {
  piePage ||= (async () => {
    const tab = await chrome.tabs.create({ url: `chrome-extension://${PIE}/popover.html`, active: false });
    helperTabs.add(tab.id);
    for (let i = 0; i < 50 && (await chrome.tabs.get(tab.id)).status !== 'complete'; i++) await sleep(100);
    await chrome.debugger.attach({ tabId: tab.id }, '1.3');
    return tab.id;
  })().catch(e => { piePage = null; throw e; });
  const tabId = await piePage;
  const expression = `new Promise(r => chrome.runtime.sendMessage(${JSON.stringify({ name, payload })},
    v => r({ v, err: chrome.runtime.lastError?.message || '', href: location.href })))`;
  const r = await chrome.debugger.sendCommand({ tabId }, 'Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text);
  const { v, err, href } = r.result?.value || {};
  if (err) throw new Error(`${err} (${href})`);
  return v;
}
/// Closes the hidden Pie page once a change is done.
async function pieDone() {
  const p = piePage;
  piePage = null;
  const tabId = await quiet(p);
  if (!tabId) return;
  await quiet(chrome.debugger.detach({ tabId }));
  helperTabs.delete(tabId);
  await quiet(chrome.tabs.remove(tabId));
}

/// Returns true once Pie reports the site paused (or not).
/// Pie pauses and unpauses only the site in the front tab, as its own popover does. So the change is made
/// when the site is in front (it is, when the site popover is used) and otherwise waits until it is; it also
/// waits while Pie is switched off.
let pieQueue = Promise.resolve();
/// One Pie change at a time: they share the hidden Pie page.
function pieQueued(fn) {
  const r = pieQueue.then(fn);
  pieQueue = r.catch(() => {});
  return r;
}
function pieSet(h, paused) { return pieQueued(() => pieSetNow(h, paused)); }
async function pieSetNow(h, paused) {
  if (!(await quiet(chrome.management.get(PIE)))?.enabled) return markPiePending(h);
  const [front] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!front || helperTabs.has(front.id) || hostname(front.url || '') !== h) return markPiePending(h);
  const ok = await (async () => {
    const tab = { id: front.id, url: front.url };
    // Pie's unpause runs only for exactly 0, the value its popover sends.
    await pieSend('adblock:action:setSettings', { tab, adblockSettings: { pausedForCurrentDomain: paused ? true : 0 } });
    for (let i = 0; i < 20; i++) {
      const s = await pieSend('adblock:action:getSettings');
      if (!!s?.pausedDomains?.[h] === paused) { await quiet(chrome.tabs.reload(front.id)); return true; }
      await sleep(150);
    }
    return false;
  })().catch(e => { lastPieError = String(e?.message || e); return false; }).finally(pieDone);
  if (!ok) {
    await markPiePending(h);
    toShell({ type: 'toast', text: 'The ad blocker did not take the change for this site' });
  }
  return ok;
}
let lastPieError = '';
async function markPiePending(h) {
  const { piePending = [] } = await chrome.storage.local.get('piePending');
  if (!piePending.includes(h)) await chrome.storage.local.set({ piePending: [...piePending, h] });
  return false;
}
/// A waiting change for the site now in front.
function pieFront() { return pieQueued(pieFrontNow); }
async function pieFrontNow() {
  const { piePending = [] } = await chrome.storage.local.get('piePending');
  if (!piePending.length) return;
  const [front] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  const h = hostname(front?.url || '');
  if (!h || !piePending.includes(h) || front.status !== 'complete') return;
  await chrome.storage.local.set({ piePending: piePending.filter(x => x !== h) });
  await pieSetNow(h, sites[h]?.adblock === false);
}
/// Site changes made while Pie was off, applied once it is on again.
async function pieCatchUp() {
  const { piePending = [] } = await chrome.storage.local.get('piePending');
  if (!piePending.length) return;
  await chrome.storage.local.remove('piePending');
  for (const h of piePending) await pieSet(h, sites[h]?.adblock === false);
}

// ---------- history ----------
/// Removes history older than the limit in settings: pages, visits and, with them, the engine's favicons,
/// thumbnails, visited links and address bar suggestions for those pages; and old downloads list entries.
/// Bookmarks, passwords and cookies are not touched. The launcher compacts the databases at the next lock.
async function sweepHistory() {
  const days = Number(settings.historyDays ?? 30);
  if (!(days > 0)) return;
  const cutoff = Date.now() - days * 86400000;
  const before = new Date(cutoff).toISOString();
  const old = await chrome.history.search({ text: '', startTime: 0, endTime: cutoff, maxResults: 1 });
  const oldDownloads = [...await chrome.downloads.search({ endedBefore: before, limit: 1 }),
    ...await chrome.downloads.search({ startedBefore: before, state: 'interrupted', limit: 1 })];
  if (!old.length && !oldDownloads.length) return;
  await chrome.history.deleteRange({ startTime: 0, endTime: cutoff });
  await quiet(chrome.downloads.erase({ endedBefore: before }));
  await quiet(chrome.downloads.erase({ startedBefore: before, state: 'interrupted' }));
  post({ type: 'compact' });
}

async function deleteHistory(span) {
  const since = { hour: Date.now() - 3600000, day: Date.now() - 86400000, all: 0 }[span];
  if (since === undefined) return;
  await chrome.browsingData.remove({ since }, { history: true, downloads: true });
  post({ type: 'compact' });
  toShell({ type: 'toast', text: 'History deleted' });
}

connect();

// Compares free, no-login VPN extensions from the Chrome Web Store on real throughput and latency.
// Usage: node scripts/vpnbench.mjs <chrome binary> <out dir>
// Each extension runs alone in a fresh profile. It is connected with its own popup (generic clicks on its connect
// and first-run buttons), then measured against Cloudflare's speed endpoints and three popular sites.
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, existsSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const connectClick = new Function(readFileSync(new URL('../extension/core/vpn-click.js', import.meta.url), 'utf8') + '; return connectClick;')();


const [chrome, out = 'vpnbench'] = process.argv.slice(2);
mkdirSync(out, { recursive: true });
const sleep = ms => new Promise(r => setTimeout(r, ms));

export const CANDIDATES = {
  'Planet VPN': 'hipncndjamdcmphkgngojegjblibadbe',
  'Browsec': 'omghfjlpggmjjaagoclmmobgdodcjboh',
  'Touch VPN': 'bihmplhobchoageeokmgbdihknkjbknd',
  'Hola': 'gkojfkhlekighikafcpjkiklfbnlmeio',
  'VeePN': 'majdfhpaihoncoakbjgbdhglocklcgno',
  '1ClickVPN': 'fcfhplploccackoneaefokcmbjfbkenj',
  'Hotspot Shield': 'nlbejmccbhkncgokjcmghpfloaajcffj',
  'uVPN': 'jaoafpkngncfpfggjefnekilbkcpjdgp',
  'CyberGhost': 'ffbkglfijbcbgblgflchnbphjdllaogb',
  'Urban VPN': 'eppiocemhmnlbhjplcgkofciiegomcon',
  'VPNLY': 'lneaocagcijjdpkcabeanfpdbmapcjjg',
  'Free VPN (jcbii)': 'jcbiifklmgnkppebelchllpdbnibihel',
};
const SITES = ['https://www.google.com/', 'https://en.wikipedia.org/wiki/Main_Page', 'https://www.amazon.com/'];

function unpack(id) {
  const dir = join(out, 'ext', id);
  if (existsSync(join(dir, 'manifest.json'))) return dir;
  mkdirSync(dir, { recursive: true });
  const crx = join(out, 'ext', id + '.crx');
  execFileSync('curl', ['-sL', '-o', crx, `https://clients2.google.com/service/update2/crx?response=redirect&prodversion=150.0&acceptformat=crx2,crx3&x=id%3D${id}%26uc`]);
  try { execFileSync('unzip', ['-qo', crx, '-d', dir]); } catch { /* the CRX header makes unzip warn */ }
  return dir;
}

class Browser {
  static async start(ext) {
    const profile = mkdtempSync(join(tmpdir(), 'vb'));
    const args = [`--user-data-dir=${profile}`, '--remote-debugging-port=0', '--no-first-run', '--no-default-browser-check',
      '--disable-sync', '--extensions-on-extension-urls', 'about:blank'];
    if (ext) args.push(`--load-extension=${ext}`, `--disable-extensions-except=${ext}`);
    const proc = spawn(chrome, args, { stdio: 'ignore' });
    let port;
    for (let i = 0; i < 100 && !port; i++) {
      await sleep(200);
      try { port = readFileSync(join(profile, 'DevToolsActivePort'), 'utf8').split('\n'); } catch { }
    }
    if (!port) throw new Error('browser did not start');
    const b = new Browser();
    b.proc = proc; b.profile = profile;
    b.ws = new WebSocket(`ws://127.0.0.1:${port[0]}${port[1]}`);
    b.n = 0; b.wait = new Map(); b.events = [];
    b.ws.onmessage = e => {
      const m = JSON.parse(e.data);
      if (m.id && b.wait.has(m.id)) { b.wait.get(m.id)(m); b.wait.delete(m.id); } else b.events.push(m);
    };
    await new Promise(r => { b.ws.onopen = r; });
    return b;
  }
  send(method, params = {}, sessionId, timeout = 30000) {
    const id = ++this.n;
    this.ws.send(JSON.stringify({ id, method, params, sessionId }));
    return new Promise((ok, no) => {
      const t = setTimeout(() => { this.wait.delete(id); no(new Error(`${method} timed out`)); }, timeout);
      this.wait.set(id, m => { clearTimeout(t); m.error ? no(new Error(m.error.message)) : ok(m.result); });
    });
  }
  async attach(targetId) {
    return (await this.send('Target.attachToTarget', { targetId, flatten: true })).sessionId;
  }
  async tab(url = 'about:blank') {
    const { targetId } = await this.send('Target.createTarget', { url });
    const s = await this.attach(targetId);
    await this.send('Page.enable', {}, s);
    return { targetId, s };
  }
  async eval(s, expression, timeout = 30000) {
    const r = await this.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true }, s, timeout);
    return r.result?.value;
  }
  async go(t, url, ms = 30000) {
    this.events.length = 0;
    const start = Date.now();
    await this.send('Page.navigate', { url }, t.s);
    while (Date.now() - start < ms) {
      if (this.events.some(e => e.method === 'Page.loadEventFired' && e.sessionId === t.s)) return true;
      await sleep(100);
    }
    return false;
  }
  async close() {
    try { await this.send('Browser.close', {}, undefined, 5000); } catch { }
    this.proc.kill('SIGKILL');
    try { rmSync(this.profile, { recursive: true, force: true }); } catch { }
  }
}

/// Exit IP and place, latency (5 small requests) and download speed (up to 25 MB or 20 s), then three site loads.
async function measure(b, label) {
  const t = await b.tab();
  const r = { label };
  try {
    r.reached = await b.go(t, 'https://speed.cloudflare.com/cdn-cgi/trace', 40000);
    const trace = await b.eval(t.s, 'document.body.innerText', 10000) || '';
    for (const k of ['ip', 'loc', 'colo']) r[k] = (trace.match(new RegExp(`^${k}=(.*)$`, 'm')) || [])[1];
    r.latencyMs = await b.eval(t.s, `(async () => { const v = [];
      for (let i = 0; i < 6; i++) { const s = performance.now(); await (await fetch('/__down?bytes=0&r=' + Math.random(), { cache: 'no-store' })).arrayBuffer(); v.push(performance.now() - s); }
      v.shift(); v.sort((a, b) => a - b); return Math.round(v[2]); })()`, 60000);
    r.mbps = await b.eval(t.s, `(async () => { const s = performance.now(); let n = 0;
      const res = await fetch('/__down?bytes=25000000&r=' + Math.random(), { cache: 'no-store' }); const rd = res.body.getReader();
      while (performance.now() - s < 20000) { const { done, value } = await rd.read(); if (done) break; n += value.length; }
      rd.cancel().catch(() => {}); return +(n * 8 / ((performance.now() - s) / 1000) / 1e6).toFixed(1); })()`, 40000);
    r.sites = [];
    for (const url of SITES) {
      const ok = await b.go(t, url, 30000);
      const n = ok ? await b.eval(t.s, `(() => { const e = performance.getEntriesByType('navigation')[0];
        return { dns: Math.round(e.domainLookupEnd - e.domainLookupStart), ttfb: Math.round(e.responseStart), load: Math.round(e.loadEventEnd || performance.now()) }; })()`, 10000) : null;
      r.sites.push({ url, ...(n || { failed: true }) });
    }
    const loads = r.sites.filter(s => !s.failed).map(s => s.load).sort((a, b) => a - b);
    r.siteLoadMedianMs = loads.length ? loads[Math.floor(loads.length / 2)] : null;
  } catch (e) { r.error = String(e.message || e); }
  await b.send('Target.closeTarget', { targetId: t.targetId }).catch(() => {});
  return r;
}

/// Is a proxy from the extension in force? Read from the extension's own service worker.
async function proxyOn(b, ext) {
  const { targetInfos } = await b.send('Target.getTargets');
  const sw = targetInfos.find(t => t.type === 'service_worker' && t.url.startsWith(`chrome-extension://${ext}/`));
  if (!sw) return false;
  const s = await b.attach(sw.targetId);
  const v = await b.eval(s, 'new Promise(r => chrome.proxy.settings.get({}, d => r(d.levelOfControl + " " + d.value.mode)))', 5000).catch(() => '');
  await b.send('Target.detachFromTarget', { sessionId: s }).catch(() => {});
  return /controlled_by_this_extension/.test(v) && !/(direct|system)$/.test(v);
}

let directIp = '';
async function exitIp(b) {
  const t = await b.tab();
  let ip = '';
  if (await b.go(t, 'https://speed.cloudflare.com/cdn-cgi/trace', 15000).catch(() => false)) {
    ip = ((await b.eval(t.s, 'document.body.innerText', 5000).catch(() => '')) || '').match(/^ip=(.*)$/m)?.[1] || '';
  }
  await b.send('Target.closeTarget', { targetId: t.targetId }).catch(() => {});
  return ip || directIp;
}

async function connect(b, id, name) {
  const manifest = JSON.parse(readFileSync(join(unpack(id), 'manifest.json'), 'utf8').replace(/^﻿/, ''));
  const popup = (manifest.action || manifest.browser_action || {}).default_popup;
  // The extension's own worker, not one of the engine's built-in component extensions.
  const worker = (manifest.background || {}).service_worker || '';
  const { targetInfos } = await b.send('Target.getTargets');
  // Several built-in extensions also run a background.js; the one with this manifest's version and popup is ours.
  let ext;
  for (const t of targetInfos.filter(t => t.type === 'service_worker' && worker && t.url.endsWith('/' + worker))) {
    const s = await b.attach(t.targetId);
    const m = await b.eval(s, 'JSON.stringify(chrome.runtime.getManifest())', 5000).catch(() => '{}');
    await b.send('Target.detachFromTarget', { sessionId: s }).catch(() => {});
    const o = JSON.parse(m || '{}');
    if (o.version === manifest.version && (o.action || o.browser_action || {}).default_popup === popup) {
      ext = t.url.match(/^chrome-extension:\/\/([a-p]{32})\//)[1];
    }
  }
  if (process.env.VPNBENCH_DEBUG) console.log(targetInfos.map(t => t.type + ' ' + t.url).join('\n'));
  if (!ext || !popup) return { connected: false, why: 'no popup or id' };
  const t = await b.tab(`chrome-extension://${ext}/${popup}`);
  const clicks = [];
  if (process.env.VPNBENCH_DUMP) {
    // For writing a provider's connect steps: its first screens and everything clickable on them.
    for (const n of [1, 2, 3]) {
      await sleep(5000);
      const shot = await b.send('Page.captureScreenshot', { format: 'png' }, t.s).catch(() => null);
      if (shot) writeFileSync(join(out, `${name.replace(/\W+/g, '-')}-dump${n}.png`), Buffer.from(shot.data, 'base64'));
      const dump = await b.eval(t.s, `(() => { const out = []; const walk = r => { for (const e of r.querySelectorAll('*')) {
        if (e.shadowRoot) walk(e.shadowRoot);
        const c = getComputedStyle(e).cursor === 'pointer' || /^(BUTTON|A|INPUT)$/.test(e.tagName) || e.getAttribute('role') === 'button';
        if (c && e.getBoundingClientRect().width) out.push(e.tagName + ' .' + (e.className && e.className.baseVal === undefined ? e.className : '') + ' #' + e.id + ' "' + (e.innerText || e.value || e.getAttribute('aria-label') || '').trim().slice(0, 40) + '"'); } };
        walk(document); return out.slice(0, 60).join('\\n'); })()`, 5000).catch(e => String(e));
      writeFileSync(join(out, `${name.replace(/\W+/g, '-')}-dump${n}.txt`), dump || '');
      if (n === 1) { const c = await b.eval(t.s, `(${connectClick})()`, 5000).catch(() => ''); clicks.push(c); }
    }
    return { connected: false, dumped: true, clicks };
  }
  const start = Date.now();
  let connected = false;
  // Connected only when a proxy is set and traffic really leaves from another address.
  while (Date.now() - start < 90000 && !(connected = await proxyOn(b, ext) && (await exitIp(b)) !== directIp)) {
    await sleep(2500);
    const c = await b.eval(t.s, `(${connectClick})()`, 5000).catch(e => 'error ' + e.message);
    if (c) clicks.push(c);
  }
  const shot = await b.send('Page.captureScreenshot', { format: 'png' }, t.s).catch(() => null);
  if (shot) writeFileSync(join(out, `${name.replace(/\W+/g, '-')}.png`), Buffer.from(shot.data, 'base64'));
  // Some proxies take a moment after the setting appears.
  if (connected) await sleep(3000);
  return { connected, seconds: Math.round((Date.now() - start) / 1000), clicks: clicks.slice(0, 12) };
}

const results = { started: new Date().toISOString(), runs: [] };
const save = () => writeFileSync(join(out, 'vpnbench.json'), JSON.stringify(results, null, 1));
const only = process.env.VPNBENCH_ONLY ? process.env.VPNBENCH_ONLY.split(',') : null;

for (const round of [1, 2]) {
  let b = await Browser.start();
  const d = { name: 'direct', round, ...(await measure(b, 'direct')) };
  directIp ||= d.ip;
  results.runs.push(d);
  await b.close();
  save();
  for (const [name, id] of Object.entries(CANDIDATES)) {
    if (only && !only.includes(name)) continue;
    // The second round only for the ones that connected and moved data the first time.
    const first = results.runs.find(r => r.name === name && r.round === 1);
    if (round === 2 && !(first?.connected && first?.mbps > 0)) continue;
    let r = { name, id, round };
    try {
      b = await Browser.start(unpack(id));
      await sleep(4000);
      Object.assign(r, await connect(b, id, name));
      if (r.connected) Object.assign(r, await measure(b, name));
    } catch (e) { r.error = String(e.message || e); }
    await b?.close();
    console.log(JSON.stringify(r));
    results.runs.push(r);
    save();
  }
}
console.log('done');

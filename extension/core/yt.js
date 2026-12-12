// Cove's YouTube tools: speed keys, sponsor skipping, loop, 1080p, no autoplay, hiding Shorts and comments,
// and the transcript panel. Every tool has its own switch in Cove's settings. Failures stay quiet.
(() => {
  if (window.__coveYTTools) return;
  window.__coveYTTools = true;
  const T = window.CoveTranscript;
  let s = {};
  const on = key => s[key] !== false;
  const flag = key => s[key] === true;
  const video = () => document.querySelector(location.pathname.startsWith('/shorts/') ? '#shorts-player video' : '#movie_player video')
    || document.querySelector('video');

  // ---------- page style ----------
  const style = document.createElement('style');
  function applyStyle() {
    style.textContent = [
      flag('ytHideShorts') && `ytd-reel-shelf-renderer, ytd-rich-shelf-renderer[is-shorts], ytd-rich-section-renderer:has(ytd-rich-shelf-renderer[is-shorts]),
        ytd-guide-entry-renderer:has(a[title="Shorts"]), ytd-mini-guide-entry-renderer[aria-label="Shorts"],
        grid-shelf-view-model:has(ytm-shorts-lockup-view-model), yt-chip-cloud-chip-renderer:has([title="Shorts"]) { display: none !important; }`,
      flag('ytHideComments') && `ytd-comments#comments, #comments.ytd-watch-flexy { display: none !important; }`,
    ].filter(Boolean).join('\n');
    if (!style.isConnected) (document.head || document.documentElement).append(style);
  }

  // ---------- small notes over the video ----------
  function note(text) {
    const v = video();
    const box = v?.closest('#movie_player, #shorts-player') || document.body;
    let n = box.querySelector(':scope > .cove-note');
    if (!n) {
      n = document.createElement('div');
      n.className = 'cove-note';
      n.style.cssText = 'position:absolute;top:16px;left:50%;transform:translateX(-50%);z-index:80;padding:8px 14px;border-radius:999px;'
        + 'background:rgba(11,18,32,.82);color:#E6EDF7;font:600 14px -apple-system,system-ui,sans-serif;pointer-events:none;transition:opacity .2s';
      box.append(n);
    }
    n.textContent = text;
    n.style.opacity = '1';
    clearTimeout(n.timer);
    n.timer = setTimeout(() => { n.style.opacity = '0'; }, 900);
  }

  // ---------- speed keys ----------
  const typing = e => e.composedPath().some(el => el instanceof HTMLElement && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName)));
  const keyText = e => [e.ctrlKey && 'ctrl', e.altKey && 'opt', e.shiftKey && 'shift', e.metaKey && 'cmd'].filter(Boolean).concat(e.key.toLowerCase()).join('+');
  document.addEventListener('keydown', e => {
    if (!on('ytSpeed') || typing(e)) return;
    const k = keyText(e), short = s.shortcuts || {};
    const step = k === (short.slower || '[') ? -0.25 : k === (short.faster || ']') ? 0.25 : 0;
    const v = video();
    if (!step || !v) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    v.playbackRate = Math.min(3, Math.max(0.25, Math.round((v.playbackRate + step) * 4) / 4));
    note(`${v.playbackRate}×`);
  }, true);

  // ---------- sponsor segments ----------
  let segments = [], segmentsFor = '';
  async function loadSegments(id) {
    segmentsFor = id;
    segments = [];
    if (!on('ytSponsor') || !id) return;
    const got = await chrome.runtime.sendMessage({ type: 'sponsor', id }).catch(() => []);
    if (segmentsFor === id) segments = Array.isArray(got) ? got : [];
  }
  document.addEventListener('timeupdate', e => {
    const v = e.target;
    if (!(v instanceof HTMLVideoElement) || !segments.length || !on('ytSponsor')) return;
    const t = v.currentTime;
    const hit = segments.find(([a, b]) => t >= a && t < b - 0.3);
    if (hit) { v.currentTime = hit[1]; note('Skipped sponsor'); }
  }, true);

  // ---------- loop button ----------
  const LOOP_SVG = '<svg viewBox="0 0 24 24" width="100%" height="100%" fill="none" stroke="#fff" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">'
    + '<path d="M7 9h9a3 3 0 0 1 0 6h-1"/><path d="M9 6 6 9l3 3"/><path d="M17 15H8a3 3 0 0 1 0-6"/></svg>';
  function loopButton() {
    const bar = document.querySelector('#movie_player .ytp-right-controls');
    const old = bar?.querySelector('.cove-loop');
    if (!on('ytLoop') || !bar) { old?.remove(); return; }
    const v = video();
    if (old) { old.setAttribute('aria-pressed', String(!!v?.loop)); old.style.opacity = v?.loop ? '1' : '.6'; return; }
    const b = document.createElement('button');
    b.className = 'ytp-button cove-loop';
    b.title = 'Loop';
    b.setAttribute('aria-label', 'Loop');
    b.style.cssText = 'padding:10px;opacity:.6';
    b.innerHTML = LOOP_SVG;
    b.onclick = () => { const v = video(); if (v) { v.loop = !v.loop; note(v.loop ? 'Loop on' : 'Loop off'); loopButton(); } };
    bar.prepend(b);
  }

  // ---------- autoplay and quality ----------
  function noAutoplay() {
    if (!on('ytNoAutoplay')) return;
    const t = document.querySelector('.ytp-autonav-toggle-button[aria-checked="true"]');
    if (t) (t.closest('button') || t).click();
  }
  document.addEventListener('loadeddata', e => {
    if (e.target instanceof HTMLVideoElement && on('ytQuality')) window.postMessage({ cove: 'quality' }, location.origin);
  }, true);

  // ---------- transcript ----------
  let current = { id: '', lines: [], languages: [], state: 'idle', lang: '' };
  let host, root, panelHost, panelRoot, nonce = 0;

  const cacheKey = (id, lang) => `tr:${id}:${lang || ''}`;
  async function cached(id, lang) {
    const k = cacheKey(id, lang);
    return (await chrome.storage.local.get(k))[k];
  }
  /// Kept in the extension's storage, which lives in the profile inside the encrypted volume. The oldest go first.
  async function keep(id, lang, result) {
    const k = cacheKey(id, lang);
    const { trIndex = [] } = await chrome.storage.local.get('trIndex');
    const index = [k, ...trIndex.filter(x => x !== k)];
    const drop = index.splice(150);
    await chrome.storage.local.set({ [k]: { ...result, at: Date.now() }, trIndex: index });
    if (drop.length) await chrome.storage.local.remove(drop);
  }

  function ask(id, lang) {
    const n = ++nonce;
    return new Promise(resolve => {
      const done = e => {
        if (e.source !== window || e.data?.cove !== 'transcript-result' || e.data.nonce !== n) return;
        window.removeEventListener('message', done);
        clearTimeout(timer);
        resolve(e.data.result || { lines: [] });
      };
      const timer = setTimeout(() => { window.removeEventListener('message', done); resolve({ lines: [], languages: [] }); }, 20000);
      window.addEventListener('message', done);
      window.postMessage({ cove: 'transcript-request', id, lang, nonce: n }, location.origin);
    });
  }

  async function fetchTranscript(id, lang = '') {
    current = { id, lines: [], languages: [], state: 'loading', lang };
    render();
    let r = await cached(id, lang).catch(() => null);
    if (!r) {
      r = await ask(id, lang);
      if (r.lines?.length) await keep(id, lang, r).catch(() => {});
    }
    if (current.id !== id) return;
    current = { id, lines: r.lines || [], languages: r.languages || [], state: r.lines?.length ? 'ready' : 'none', lang };
    render();
  }

  const PANEL_CSS = `
    :host { all: initial; }
    * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif; }
    .open { display: inline-flex; align-items: center; gap: 8px; height: 34px; padding: 0 14px; margin: 10px 0 4px; border-radius: 999px;
      border: 1px solid rgba(96,165,250,.35); background: rgba(59,130,246,.14); color: #DCE8FA; font: 600 13px/1 inherit; cursor: pointer;
      transition: background .15s, transform .12s; }
    .open:hover { background: rgba(59,130,246,.24); }
    .open:active { transform: scale(.97); }
    .open svg { width: 16px; height: 16px; }
    .float .open { position: fixed; right: 24px; top: 84px; z-index: 2147483000; margin: 0; background: rgba(11,18,32,.86); }
    .panel { position: fixed; top: 72px; right: 16px; bottom: 16px; width: min(400px, 92vw); z-index: 2147483001; display: flex; flex-direction: column;
      border-radius: 14px; background: rgba(18,28,46,.96); color: #E6EDF7; border: 1px solid rgba(230,237,247,.1);
      box-shadow: 0 18px 48px rgba(0,0,0,.45); backdrop-filter: blur(18px); overflow: hidden;
      transform-origin: top right; animation: in .2s cubic-bezier(.23,1,.32,1); }
    @keyframes in { from { opacity: 0; transform: translateY(-6px) scale(.98); } }
    @media (prefers-reduced-motion: reduce) { .panel { animation-duration: .01s; } }
    header { display: flex; align-items: center; gap: 8px; padding: 14px 14px 10px; }
    h2 { margin: 0; flex: 1; font: 650 15px/1.2 inherit; }
    button.icon { width: 30px; height: 30px; border-radius: 8px; border: 0; background: transparent; color: #9DB0CC; cursor: pointer; font-size: 16px; }
    button.icon:hover { background: rgba(230,237,247,.08); color: #E6EDF7; }
    .tools { display: flex; flex-wrap: wrap; gap: 8px; padding: 0 14px 10px; align-items: center; }
    input[type=search], select { height: 30px; border-radius: 8px; border: 1px solid rgba(230,237,247,.12); background: rgba(11,18,32,.7);
      color: #E6EDF7; padding: 0 10px; font: 13px inherit; outline: none; }
    input[type=search] { flex: 1; min-width: 140px; }
    input:focus-visible, select:focus-visible, button:focus-visible { box-shadow: 0 0 0 2px #60A5FA; }
    select { max-width: 160px; }
    label { display: inline-flex; gap: 6px; align-items: center; font: 12.5px inherit; color: #9DB0CC; cursor: pointer; }
    .act { height: 30px; padding: 0 10px; border-radius: 8px; border: 1px solid rgba(230,237,247,.12); background: transparent; color: #E6EDF7;
      font: 600 12.5px inherit; cursor: pointer; }
    .act:hover { background: rgba(230,237,247,.07); }
    ol { list-style: none; margin: 0; padding: 4px 8px 14px; overflow: auto; flex: 1; }
    li { display: flex; gap: 10px; padding: 7px 8px; border-radius: 8px; cursor: pointer; font: 13.5px/1.45 inherit; color: #CBD6E6; }
    li:hover { background: rgba(230,237,247,.06); }
    li.now { background: rgba(59,130,246,.2); color: #fff; }
    li time { flex: none; color: #60A5FA; font: 600 12px/1.9 ui-monospace, SFMono-Regular, Menlo, monospace; min-width: 44px; }
    .hide-times li time { display: none; }
    mark { background: rgba(96,165,250,.35); color: inherit; border-radius: 3px; }
    .empty { padding: 28px 18px; color: #9DB0CC; font: 13.5px/1.5 inherit; text-align: center; }`;
  const ICON = '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><rect x="3" y="2.5" width="10" height="11" rx="2"/><path d="M5.5 6h5M5.5 8.5h5M5.5 11h3"/></svg>';
  let panelOpen = false, times = true, query = '';

  function mount() {
    const id = T.videoId(location.href);
    const shorts = location.pathname.startsWith('/shorts/');
    if (!on('ytTranscript') || !id) { host?.remove(); host = null; panelHost?.remove(); panelOpen = false; return; }
    const below = shorts ? null : document.querySelector('ytd-watch-flexy #below, ytd-watch-flexy #primary-inner #below');
    if (!host) {
      host = document.createElement('cove-transcript');
      root = host.attachShadow({ mode: 'closed' });
    }
    const place = below || document.body;
    if (host.parentElement !== place) (below ? below.prepend(host) : document.body.append(host));
    host.className = below ? '' : 'float';
    render();
  }

  function render() {
    if (!root) return;
    const shell = document.createElement('div');
    shell.className = host.className;
    const open = document.createElement('button');
    open.className = 'open';
    open.innerHTML = ICON + '<span>Cove Transcript</span>';
    open.setAttribute('aria-expanded', String(panelOpen));
    open.onclick = () => toggle();
    shell.append(open);
    const css = () => Object.assign(document.createElement('style'), { textContent: PANEL_CSS });
    root.replaceChildren(css(), shell);
    // The panel gets its own host at the top of the page, so no YouTube layer can sit above it.
    if (!panelHost) {
      panelHost = document.createElement('cove-transcript-panel');
      panelRoot = panelHost.attachShadow({ mode: 'closed' });
    }
    if (!panelHost.isConnected) document.documentElement.append(panelHost);
    if (panelOpen) panelRoot.replaceChildren(css(), panel());
    else panelRoot.replaceChildren();
  }

  function panel() {
    const p = document.createElement('section');
    p.className = 'panel' + (times ? '' : ' hide-times');
    p.setAttribute('role', 'dialog');
    p.setAttribute('aria-label', 'Transcript');
    p.innerHTML = `<header><h2>Transcript</h2><button class="icon" aria-label="Close transcript">✕</button></header>
      <div class="tools"><input type="search" placeholder="Search transcript" aria-label="Search transcript">
      <select aria-label="Language"></select></div>
      <div class="tools"><label><input type="checkbox"> Timestamps</label>
      <button class="act copy">Copy all</button><button class="act save">Download .txt</button></div><ol></ol>`;
    p.querySelector('header button').onclick = () => toggle(false);
    const search = p.querySelector('input[type=search]');
    search.value = query;
    search.oninput = () => { query = search.value; fill(p); };
    const box = p.querySelector('input[type=checkbox]');
    box.checked = times;
    box.onchange = () => { times = box.checked; p.classList.toggle('hide-times', !times); };
    const sel = p.querySelector('select');
    for (const l of current.languages) {
      const o = new Option(l.name, l.params, false, !!l.selected);
      sel.append(o);
    }
    sel.hidden = current.languages.length < 2;
    sel.onchange = () => fetchTranscript(current.id, sel.value);
    p.querySelector('.copy').onclick = async () => {
      await navigator.clipboard.writeText(T.asText(current.lines, times)).catch(() => {});
      chrome.runtime.sendMessage({ type: 'toast', text: 'Transcript copied' }).catch(() => {});
    };
    p.querySelector('.save').onclick = () => {
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([T.asText(current.lines, times)], { type: 'text/plain' }));
      const title = (document.title.replace(/ - YouTube$/, '') || current.id).replace(/[\\/:*?"<>|]+/g, ' ').slice(0, 80);
      a.download = `${title} transcript.txt`;
      a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 5000);
    };
    p.addEventListener('keydown', e => { if (e.key === 'Escape') toggle(false); });
    fill(p);
    setTimeout(() => search.focus(), 0);
    return p;
  }

  function fill(p) {
    const list = p.querySelector('ol');
    list.replaceChildren();
    const msg = t => { const d = document.createElement('div'); d.className = 'empty'; d.textContent = t; list.append(d); };
    if (current.state === 'loading') return msg('Loading the transcript…');
    if (current.state !== 'ready') return msg('No transcript available for this video');
    const show = T.search(current.lines, query);
    if (!show.length) return msg('No line matches your search');
    const words = query.toLowerCase().split(/\s+/).filter(Boolean);
    for (const i of show) {
      const l = current.lines[i];
      const li = document.createElement('li');
      li.dataset.i = i;
      li.tabIndex = 0;
      const t = document.createElement('time');
      t.textContent = T.stamp(l.start);
      const span = document.createElement('span');
      // Highlights search words without putting page text into HTML.
      let rest = l.text;
      while (rest) {
        const low = rest.toLowerCase();
        const hits = words.map(w => [low.indexOf(w), w]).filter(([n]) => n >= 0).sort((a, b) => a[0] - b[0]);
        if (!hits.length) { span.append(rest); break; }
        const [n, w] = hits[0];
        span.append(rest.slice(0, n));
        const m = document.createElement('mark');
        m.textContent = rest.slice(n, n + w.length);
        span.append(m);
        rest = rest.slice(n + w.length);
      }
      li.append(t, span);
      const jump = () => { const v = video(); if (v) { v.currentTime = l.start; v.play().catch(() => {}); } };
      li.onclick = jump;
      li.onkeydown = e => { if (e.key === 'Enter') jump(); };
      list.append(li);
    }
  }

  document.addEventListener('timeupdate', e => {
    if (!panelOpen || !(e.target instanceof HTMLVideoElement) || current.state !== 'ready') return;
    const i = T.lineAt(current.lines, e.target.currentTime);
    const list = panelRoot?.querySelector('ol');
    if (!list) return;
    const was = list.querySelector('li.now');
    const now = list.querySelector(`li[data-i="${i}"]`);
    if (was === now) return;
    was?.classList.remove('now');
    now?.classList.add('now');
    if (now && !list.matches(':hover')) now.scrollIntoView({ block: 'nearest' });
  }, true);

  function toggle(want) {
    panelOpen = want ?? !panelOpen;
    if (!host) mount();
    const id = T.videoId(location.href);
    if (panelOpen && id && current.id !== id) fetchTranscript(id);
    render();
  }

  chrome.runtime.onMessage.addListener(m => { if (m.type === 'cove-transcript' && T.videoId(location.href)) toggle(); });

  // ---------- page changes ----------
  let lastId = null;
  function changed() {
    applyStyle();
    loopButton();
    noAutoplay();
    const id = T.videoId(location.href);
    if (id !== lastId) {
      lastId = id;
      loadSegments(id);
      panelOpen = panelOpen && !!id;
      // Fetched in the background as the video loads, so it is ready when the panel opens.
      if (id && on('ytTranscript')) fetchTranscript(id).catch(() => {});
    }
    mount();
  }
  document.addEventListener('yt-navigate-finish', changed);
  setInterval(() => { if (T.videoId(location.href) !== lastId || (lastId && !host?.isConnected && on('ytTranscript'))) changed(); else { loopButton(); noAutoplay(); } }, 1500);

  chrome.storage.local.get('settings').then(r => { s = r.settings || {}; changed(); });
  chrome.storage.onChanged.addListener(c => { if (c.settings) { s = c.settings.newValue || {}; changed(); } });
})();

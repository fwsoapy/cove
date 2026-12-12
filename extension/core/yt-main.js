// Runs in YouTube's own page world, where its player and its signed-in session live. It only answers requests
// from Cove's script on the same page and never sends anything to another site.
(() => {
  if (window.__coveYT) return;
  window.__coveYT = true;
  const T = window.CoveTranscript;
  const cfg = k => window.ytcfg?.get?.(k);
  const player = () => document.querySelector('#shorts-player') && location.pathname.startsWith('/shorts/')
    ? document.querySelector('#shorts-player') : document.querySelector('#movie_player');

  // Caption files the player itself downloads carry YouTube's own access token, which a plain request lacks.
  const heard = new Map();
  const remember = (url, text) => {
    try {
      const u = new URL(url, location.href);
      if (u.pathname === '/api/timedtext' && text) heard.set(`${u.searchParams.get('v')}:${u.searchParams.get('lang')}`, text);
    } catch { /* not a caption file */ }
  };
  const realFetch = window.fetch;
  window.fetch = function (input, init) {
    const p = realFetch.apply(this, arguments);
    const url = typeof input === 'string' ? input : input?.url;
    if (url && url.includes('/api/timedtext')) p.then(r => r.clone().text()).then(t => remember(url, t), () => {});
    return p;
  };
  const open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    if (String(url).includes('/api/timedtext')) this.addEventListener('load', () => remember(String(url), this.responseText));
    return open.apply(this, arguments);
  };

  /// Turns captions on out of sight so the player fetches the track, then puts them back as they were.
  async function viaPlayer(id, code) {
    const key = `${id}:${code}`;
    if (heard.has(key)) return heard.get(key);
    const p = player();
    if (!p?.setOption) return '';
    const hide = document.createElement('style');
    hide.textContent = '.ytp-caption-window-container, .caption-window { visibility: hidden !important; }';
    const wasOn = !!p.getOption?.('captions', 'track')?.languageCode;
    document.head.append(hide);
    try {
      p.loadModule?.('captions');
      p.setOption('captions', 'track', { languageCode: code });
      for (let i = 0; i < 40 && !heard.has(key); i++) await new Promise(r => setTimeout(r, 150));
    } finally {
      if (!wasOn) { try { p.unloadModule?.('captions'); } catch { /* player gone */ } }
      hide.remove();
    }
    return heard.get(key) || '';
  }

  async function innertube(path, body) {
    const r = await fetch(`/youtubei/v1/${path}?prettyPrint=false`, {
      method: 'POST', credentials: 'same-origin',
      headers: {
        'Content-Type': 'application/json',
        'X-Youtube-Client-Name': String(cfg('INNERTUBE_CONTEXT_CLIENT_NAME') || 1),
        'X-Youtube-Client-Version': String(cfg('INNERTUBE_CLIENT_VERSION') || ''),
      },
      body: JSON.stringify({ context: cfg('INNERTUBE_CONTEXT'), ...body }),
    });
    if (!r.ok) throw new Error('youtubei ' + r.status);
    return r.json();
  }

  /// YouTube's own transcript first (it has the language menu), the caption tracks second.
  async function load(id, lang) {
    try {
      const params = lang && !/^[a-z]{2,3}(-\w+)?$/i.test(lang) ? lang : T.transcriptParams(await innertube('next', { videoId: id }));
      if (params) {
        const r = T.fromPanel(await innertube('get_transcript', { params }));
        if (r?.lines.length) return { ...r, source: 'panel' };
      }
    } catch { /* try the tracks */ }
    try {
      let pr = player()?.getPlayerResponse?.();
      if (pr?.videoDetails?.videoId !== id) pr = window.ytInitialPlayerResponse;
      if (pr?.videoDetails?.videoId !== id) pr = await innertube('player', { videoId: id });
      const tracks = T.tracks(pr);
      const pick = tracks.find(t => t.code === lang) || tracks.find(t => !t.auto) || tracks[0];
      if (pick) {
        const direct = await fetch(pick.url + '&fmt=json3', { credentials: 'same-origin' }).then(r => r.text()).catch(() => '');
        const body = direct || await viaPlayer(id, pick.code);
        let out = { lines: [] };
        try { out = T.fromJson3(JSON.parse(body)); } catch { /* not json3 */ }
        if (out.lines.length) {
          return { ...out, source: 'tracks', languages: tracks.map(t => ({ name: t.name, params: t.code, selected: t === pick })) };
        }
      }
    } catch { /* nothing more to try */ }
    return { lines: [], languages: [] };
  }

  window.addEventListener('message', async e => {
    if (e.source !== window || !e.data || typeof e.data !== 'object') return;
    const d = e.data;
    if (d.cove === 'transcript-request') {
      const result = await load(String(d.id), d.lang ? String(d.lang) : '').catch(() => ({ lines: [], languages: [] }));
      window.postMessage({ cove: 'transcript-result', id: d.id, nonce: d.nonce, result }, location.origin);
    } else if (d.cove === 'quality') {
      // The best quality up to 1080p that this video has.
      const p = player();
      const levels = p?.getAvailableQualityLevels?.() || [];
      const order = ['hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
      const pick = order.find(q => levels.includes(q));
      if (pick) { try { p.setPlaybackQualityRange?.(pick, pick); p.setPlaybackQuality?.(pick); } catch { /* old player */ } }
    }
  });
})();

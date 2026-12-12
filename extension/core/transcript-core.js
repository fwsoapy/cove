// Reads YouTube transcript answers. Plain functions with no page access, so the tests can load them in Node.
(function (root) {
  const text = t => (t?.runs ? t.runs.map(r => r.text || '').join('') : t?.simpleText || '');
  const clean = s => s.replace(/[​\n\r\t]+/g, ' ').replace(/\s+/g, ' ').trim();

  /// The answer of youtubei/v1/get_transcript: the lines of YouTube's own transcript panel and its language menu.
  function fromPanel(json) {
    const action = (json?.actions || []).map(a => a.updateEngagementPanelAction).find(Boolean);
    const panel = action?.content?.transcriptRenderer?.content?.transcriptSearchPanelRenderer;
    if (!panel) return null;
    const segments = panel.body?.transcriptSegmentListRenderer?.initialSegments || [];
    const lines = segments.map(s => s.transcriptSegmentRenderer).filter(Boolean)
      .map(r => ({ start: Number(r.startMs) / 1000, end: Number(r.endMs) / 1000, text: clean(text(r.snippet)) }))
      .filter(l => l.text && Number.isFinite(l.start));
    const items = panel.footer?.transcriptFooterRenderer?.languageMenu?.sortFilterSubMenuRenderer?.subMenuItems || [];
    const languages = items.map(i => ({
      name: i.title || '', selected: !!i.selected, params: i.continuation?.reloadContinuationData?.continuation || '',
    })).filter(l => l.name);
    return { lines, languages };
  }

  /// A caption track fetched with fmt=json3.
  function fromJson3(json) {
    const lines = [];
    for (const e of json?.events || []) {
      if (!e.segs) continue;
      const t = clean(e.segs.map(s => s.utf8 || '').join(''));
      if (!t) continue;
      const start = (e.tStartMs || 0) / 1000;
      lines.push({ start, end: start + (e.dDurationMs || 0) / 1000, text: t });
    }
    return { lines };
  }

  /// The caption tracks a video offers. Auto-generated ones count.
  function tracks(player) {
    const list = player?.captions?.playerCaptionsTracklistRenderer?.captionTracks || [];
    return list.filter(t => t.baseUrl).map(t => ({
      name: clean(text(t.name)) || t.languageCode, code: t.languageCode, url: t.baseUrl, auto: t.kind === 'asr',
    }));
  }

  /// The key YouTube's watch page uses to open its transcript panel, found anywhere in the youtubei/v1/next answer.
  function transcriptParams(next) {
    const seen = new Set();
    const walk = o => {
      if (!o || typeof o !== 'object' || seen.has(o)) return '';
      seen.add(o);
      if (typeof o.getTranscriptEndpoint?.params === 'string') return o.getTranscriptEndpoint.params;
      for (const k in o) { const f = walk(o[k]); if (f) return f; }
      return '';
    };
    return walk(next);
  }

  /// Watch pages, Shorts, live pages and short links.
  function videoId(url) {
    try {
      const u = new URL(url);
      const id = /(^|\.)youtube\.com$/.test(u.hostname)
        ? (u.pathname === '/watch' ? u.searchParams.get('v') : (u.pathname.match(/^\/(?:shorts|live|embed)\/([\w-]{11})/) || [])[1])
        : u.hostname === 'youtu.be' ? u.pathname.slice(1, 12) : '';
      return /^[\w-]{11}$/.test(id || '') ? id : '';
    } catch { return ''; }
  }

  function stamp(seconds) {
    const s = Math.max(0, Math.floor(seconds)), h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), r = String(s % 60).padStart(2, '0');
    return h ? `${h}:${String(m).padStart(2, '0')}:${r}` : `${m}:${r}`;
  }

  function asText(lines, times) {
    return lines.map(l => (times ? `[${stamp(l.start)}] ` : '') + l.text).join('\n') + '\n';
  }

  function search(lines, q) {
    const words = q.toLowerCase().split(/\s+/).filter(Boolean);
    if (!words.length) return lines.map((_, i) => i);
    return lines.map((l, i) => [l.text.toLowerCase(), i]).filter(([t]) => words.every(w => t.includes(w))).map(([, i]) => i);
  }

  /// The line playing at a time: the last one that started.
  function lineAt(lines, t) {
    let lo = 0, hi = lines.length - 1, best = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (lines[mid].start <= t) { best = mid; lo = mid + 1; } else hi = mid - 1;
    }
    return best;
  }

  const api = { fromPanel, fromJson3, tracks, transcriptParams, videoId, stamp, asText, search, lineAt };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.CoveTranscript = api;
})(typeof window !== 'undefined' ? window : globalThis);

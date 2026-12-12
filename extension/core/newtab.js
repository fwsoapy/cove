const ACCENTS = { blue: '#3B82F6', cyan: '#06B6D4', violet: '#8B5CF6', green: '#10B981', amber: '#F59E0B', rose: '#F43F5E' };
const icon = url => {
  const u = new URL(chrome.runtime.getURL('/_favicon/'));
  u.searchParams.set('pageUrl', url);
  u.searchParams.set('size', 32);
  return Object.assign(new Image(), { src: u, alt: '' });
};
const web = url => /^https?:/.test(url || '');

function site(url, title) {
  const a = Object.assign(document.createElement('a'), { href: url, title });
  const box = document.createElement('i');
  box.append(icon(url));
  const text = document.createElement('span');
  text.textContent = title;
  a.append(box, text);
  return a;
}

async function showSettings() {
  const { notice = '', settings = {} } = await chrome.storage.local.get(['notice', 'settings']);
  document.getElementById('notice').textContent = notice;
  document.documentElement.style.setProperty('--accent', ACCENTS[settings.accent] || ACCENTS.blue);
}

chrome.topSites.get(sites => document.getElementById('sites').replaceChildren(
  ...sites.filter(s => web(s.url)).slice(0, 8).map(s => site(s.url, s.title || new URL(s.url).hostname))));
showSettings();
chrome.storage.onChanged.addListener(showSettings);

// For the visual audit in CI: text cut off or spilling out of its box, text on top of other text, and low contrast.
chrome.runtime.onMessage.addListener((m, _, reply) => {
  if (m?.type !== 'cove-layout') return;
  const shown = e => { const r = e.getBoundingClientRect(), s = getComputedStyle(e); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && +s.opacity > 0.05; };
  const els = [...document.querySelectorAll('body *')].filter(shown);
  const issues = [];
  const rgb = c => (c.match(/[\d.]+/g) || []).map(Number);
  const lum = ([r, g, b]) => [r, g, b].map(v => (v /= 255) <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4).reduce((a, v, i) => a + v * [0.2126, 0.7152, 0.0722][i], 0);
  const behind = e => {
    for (let x = e; x; x = x.parentElement) { const c = rgb(getComputedStyle(x).backgroundColor); if (c.length && (c[3] ?? 1) > 0.5) return c; }
    return rgb(getComputedStyle(document.body).backgroundColor);
  };
  for (const e of els) {
    const s = getComputedStyle(e);
    if (e.clientWidth && e.scrollWidth > e.clientWidth + 1 && !/auto|scroll/.test(s.overflowX) && s.textOverflow !== 'ellipsis')
      issues.push({ kind: s.overflowX === 'hidden' ? 'clipped' : 'overflow', el: e.tagName + (e.id ? '#' + e.id : '') });
  }
  const texts = els.filter(e => [...e.childNodes].some(n => n.nodeType === 3 && n.textContent.trim()));
  for (const e of texts) {
    const a = lum(rgb(getComputedStyle(e).color)), b = lum(behind(e)), ratio = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
    if (ratio < (parseFloat(getComputedStyle(e).fontSize) >= 24 ? 3 : 4.5)) issues.push({ kind: 'contrast', el: e.tagName + (e.id ? '#' + e.id : ''), ratio: +ratio.toFixed(2) });
  }
  for (let i = 0; i < texts.length; i++) for (let j = i + 1; j < texts.length; j++) {
    if (texts[i].contains(texts[j]) || texts[j].contains(texts[i])) continue;
    const a = texts[i].getBoundingClientRect(), b = texts[j].getBoundingClientRect();
    if (Math.min(a.right, b.right) - Math.max(a.left, b.left) > 2 && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > 2)
      issues.push({ kind: 'overlap', el: texts[i].tagName + '/' + texts[j].tagName });
  }
  reply({ checked: els.length, issues, sideScroll: document.documentElement.scrollWidth > innerWidth });
});

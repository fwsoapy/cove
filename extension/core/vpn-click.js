// Runs inside a VPN extension's own popup page: presses its first-run button (Accept, Continue, Skip...) or its
// connect button. Returns what it pressed, or '' when nothing fit. Never presses sign in, upgrade or disconnect.
// textOnly: only buttons whose words say connect or first-run, for a VPN that may already be connected, where a
// button found by its class name could be the same button now saying Disconnect.
// Used by the companion's VPN switch and by scripts/vpnbench.mjs, so the benchmark proves the code that ships.
// True when the popup says the VPN is connected: a Stop or Disconnect button, or a "Connected" label.
var vpnShowsConnected = function () {
  const all = [];
  const walk = root => { for (const e of root.querySelectorAll('*')) { all.push(e); if (e.shadowRoot) walk(e.shadowRoot); } };
  walk(document);
  const on = /^(stop|stop vpn|disconnect|disconnect vpn|turn off|turn off vpn|connected|you are connected|vpn is on|protected)$/;
  return all.some(e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && !e.children.length &&
    on.test((e.innerText || e.value || e.getAttribute('aria-label') || '').trim().toLowerCase().replace(/\s+/g, ' ')); });
};

var connectClick = function (textOnly) {
  const seen = e => { const r = e.getBoundingClientRect(); const s = getComputedStyle(e); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const all = [];
  const walk = root => { for (const e of root.querySelectorAll('*')) { all.push(e); if (e.shadowRoot) walk(e.shadowRoot); } };
  walk(document);
  const els = all.filter(e => e.matches('button,[role=button],[role=switch],a,div,span,label,input[type=checkbox],input[type=button],svg') && seen(e));
  const text = e => (e.innerText || e.value || e.getAttribute('aria-label') || e.getAttribute('title') || '').trim().toLowerCase().replace(/\s+/g, ' ');
  const never = /disconnect|upgrade|premium|buy|purchase|sign ?in|sign ?up|log ?in|register|subscribe|trial|rate|review|pro\b|turn off|stop/;
  const press = e => { e.scrollIntoView?.({ block: 'center' }); e.click(); return text(e) || String(e.className?.baseVal ?? e.className ?? e.tagName); };
  // Connect first: a first-run button left under it is pressed on the next round. Words like "free" or "done"
  // are left out because they open location lists and side panels instead.
  const byText = [
    /^(connect|connect to vpn|quick connect|turn on|start vpn|connect now|protect me|tap to connect|click to connect|connect to fastest)$/,
    /^(accept|i accept|agree|i agree|accept (and|&) continue|agree (and|&) continue|continue|got it|ok|okay|let's go|let’s go|get started|skip|allow|no,? thanks|maybe later|not now|use for free|continue (for|with) free)$/,
  ];
  for (const re of byText) {
    // The smallest element with that text: the button, not the card around it.
    const hits = els.filter(e => re.test(text(e)) && !never.test(text(e))).sort((a, b) => a.querySelectorAll('*').length - b.querySelectorAll('*').length);
    if (hits.length) return press(hits[0]);
  }
  if (textOnly) return '';
  const cls = e => String(e.className?.baseVal ?? e.className ?? '') + ' ' + (e.id || '');
  const byClass = els.filter(e => /power|connect|toggle|switch|start-?btn|main-?btn|big-?btn/i.test(cls(e)) && !/disconnect/i.test(cls(e)) && !never.test(text(e)));
  byClass.sort((a, b) => a.querySelectorAll('*').length - b.querySelectorAll('*').length);
  if (byClass.length) return 'class ' + press(byClass[0]);
  return '';
};

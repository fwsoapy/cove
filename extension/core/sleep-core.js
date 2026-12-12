// Which tabs may sleep. Shared by the companion and its tests: node --test Tests/sleep.test.js
(function (root) {
  const CHOICES = [0, 5, 10, 15, 30];
  // A tab that played sound this recently counts as still playing.
  const RECENT_SOUND = 5 * 60000;

  /// Minutes an unused tab waits before it sleeps, or 0 for never. Battery saver makes it 2.
  function minutes(settings) {
    if (settings.batterySaver) return 2;
    const m = Number(settings.sleepMinutes ?? 10);
    return CHOICES.includes(m) ? m : 10;
  }

  /// Why a tab stays awake, or '' when it may sleep. ctx.wait is how long a tab must be unused, in ms (null: never).
  /// The checks inside the page (unsent text, uploads, picture in picture, playing video) come after, in pageBusy.
  function keepAwake(tab, ctx) {
    if (tab.discarded) return 'asleep';
    if (tab.active) return 'in front';
    if (!/^https?:/.test(tab.url || '')) return 'not a web page';
    if (tab.audible) return 'sound';
    if (ctx.now - (ctx.heard[tab.id] || 0) < RECENT_SOUND) return 'recent sound';
    if (tab.pinned && ctx.keepPinned) return 'pinned';
    if (ctx.siteAwake(tab.url)) return 'site never sleeps';
    if (ctx.downloading(tab.url)) return 'download';
    if (ctx.wait == null) return 'never';
    if (ctx.now - (tab.lastAccessed || ctx.now) < ctx.wait) return 'used recently';
    return '';
  }

  /// Runs inside the page (every frame): what would be lost or cut off if it slept now, or ''.
  function pageBusy() {
    if (document.pictureInPictureElement || window.documentPictureInPicture?.window) return 'picture in picture';
    for (const m of document.querySelectorAll('video, audio')) if (!m.paused && !m.ended) return 'playing';
    for (const f of document.querySelectorAll('input[type=file]')) if (f.files && f.files.length) return 'upload';
    for (const el of document.querySelectorAll('input, textarea, select')) {
      const type = (el.type || '').toLowerCase();
      if (['hidden', 'submit', 'button', 'reset', 'image', 'file'].includes(type)) continue;
      const changed = el.tagName === 'SELECT' ? [...el.options].some(o => o.selected !== o.defaultSelected)
        : ['checkbox', 'radio'].includes(type) ? el.checked !== el.defaultChecked : el.value !== el.defaultValue;
      if (changed) return 'unsent text';
    }
    const a = document.activeElement;
    if (a && a.isContentEditable && a.textContent.trim()) return 'unsent text';
    return '';
  }

  const api = { CHOICES, RECENT_SOUND, minutes, keepAwake, pageBusy };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.CoveSleep = api;
})(typeof window !== 'undefined' ? window : globalThis);

// Runs in the page while battery saver is on: caps script animation at about 30 fps.
(() => {
  if (window.__coveSaver) return;
  Object.defineProperty(window, '__coveSaver', { value: true, configurable: true });
  const raf = window.requestAnimationFrame, caf = window.cancelAnimationFrame;
  const waiting = new Map();
  let n = 0, last = 0, scheduled = false;
  const tick = now => {
    if (now - last < 32) return void raf.call(window, tick);
    last = now;
    scheduled = false;
    const run = [...waiting.values()];
    waiting.clear();
    for (const cb of run) {
      try { cb(now); } catch (e) { reportError(e); }
    }
  };
  window.requestAnimationFrame = cb => {
    // Negative ids never collide with the browser's own.
    waiting.set(--n, cb);
    if (!scheduled) { scheduled = true; raf.call(window, tick); }
    return n;
  };
  window.cancelAnimationFrame = id => { if (!waiting.delete(id)) caf.call(window, id); };
  window.addEventListener('cove-saver-off', () => {
    window.requestAnimationFrame = raf;
    delete window.__coveSaver;
  }, { once: true });
})();

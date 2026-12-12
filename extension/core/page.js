// Tells Cove when a page puts a video in full screen, so the window can drop its toolbar and margins.
for (const name of ['fullscreenchange', 'webkitfullscreenchange']) {
  document.addEventListener(name, () => {
    chrome.runtime.sendMessage({ type: 'fullscreen', on: !!(document.fullscreenElement || document.webkitFullscreenElement) }).catch(() => {});
  });
}

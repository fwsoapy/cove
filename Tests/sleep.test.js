// Which tabs may sleep. Run: node --test Tests/sleep.test.js
const test = require('node:test');
const assert = require('node:assert');
const S = require('../extension/core/sleep-core.js');

const now = 10_000_000;
const ctx = (over = {}) => ({ now, heard: {}, keepPinned: true, wait: 10 * 60000, siteAwake: () => false, downloading: () => false, ...over });
const old = { id: 1, url: 'https://example.com/', active: false, lastAccessed: now - 11 * 60000 };

test('the delay follows the setting, and battery saver makes it 2 minutes', () => {
  assert.strictEqual(S.minutes({}), 10);
  assert.strictEqual(S.minutes({ sleepMinutes: 0 }), 0);
  assert.strictEqual(S.minutes({ sleepMinutes: 30 }), 30);
  assert.strictEqual(S.minutes({ sleepMinutes: 7 }), 10, 'a value not offered falls back to the default');
  assert.strictEqual(S.minutes({ sleepMinutes: 0, batterySaver: true }), 2);
});

test('an unused tab past the delay may sleep', () => {
  assert.strictEqual(S.keepAwake(old, ctx()), '');
});

test('every never-sleep case keeps the tab awake', () => {
  assert.strictEqual(S.keepAwake({ ...old, active: true }, ctx()), 'in front');
  assert.strictEqual(S.keepAwake({ ...old, audible: true }, ctx()), 'sound');
  assert.strictEqual(S.keepAwake(old, ctx({ heard: { 1: now - 60000 } })), 'recent sound');
  assert.strictEqual(S.keepAwake(old, ctx({ heard: { 1: now - 6 * 60000 } })), '', 'sound long ago does not count');
  assert.strictEqual(S.keepAwake({ ...old, pinned: true }, ctx()), 'pinned');
  assert.strictEqual(S.keepAwake({ ...old, pinned: true }, ctx({ keepPinned: false })), '');
  assert.strictEqual(S.keepAwake(old, ctx({ siteAwake: () => true })), 'site never sleeps');
  assert.strictEqual(S.keepAwake(old, ctx({ downloading: () => true })), 'download');
  assert.strictEqual(S.keepAwake({ ...old, lastAccessed: now - 60000 }, ctx()), 'used recently');
  assert.strictEqual(S.keepAwake(old, ctx({ wait: null })), 'never');
  assert.strictEqual(S.keepAwake({ ...old, url: 'chrome://settings/' }, ctx()), 'not a web page');
  assert.strictEqual(S.keepAwake({ ...old, discarded: true }, ctx()), 'asleep');
});

test('the page check finds unsent text, uploads, picture in picture and playing video', () => {
  const page = (els, extra = {}) => {
    global.document = { querySelectorAll: q => els.filter(e => q.split(', ').some(s => e.matches(s))), activeElement: null, ...extra };
    global.window = {};
    try { return S.pageBusy(); } finally { delete global.document; delete global.window; }
  };
  const el = (tag, props) => ({ tagName: tag.toUpperCase(), matches: s => s === tag || (s === 'input[type=file]' && props.type === 'file'), ...props });
  assert.strictEqual(page([]), '');
  assert.strictEqual(page([el('input', { type: 'text', value: 'hi', defaultValue: '' })]), 'unsent text');
  assert.strictEqual(page([el('input', { type: 'text', value: 'same', defaultValue: 'same' })]), '');
  assert.strictEqual(page([el('textarea', { value: 'draft', defaultValue: '' })]), 'unsent text');
  assert.strictEqual(page([el('input', { type: 'checkbox', checked: true, defaultChecked: false })]), 'unsent text');
  assert.strictEqual(page([el('input', { type: 'file', files: [1] })]), 'upload');
  assert.strictEqual(page([el('video', { paused: false, ended: false })]), 'playing');
  assert.strictEqual(page([el('video', { paused: true })]), '');
  assert.strictEqual(page([], { pictureInPictureElement: {} }), 'picture in picture');
});

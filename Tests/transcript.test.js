// Transcript parsing against saved YouTube answers. Run: node --test Tests/transcript.test.js
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const T = require('../extension/core/transcript-core.js');
const fixture = name => JSON.parse(fs.readFileSync(path.join(__dirname, 'fixtures', name), 'utf8'));

test('reads the transcript panel answer', () => {
  const r = T.fromPanel(fixture('get_transcript.json'));
  assert.deepStrictEqual(r.lines.map(l => l.text), ['[Music]', 'hello and welcome to the show', 'today we talk about rockets', 'see you next time']);
  assert.strictEqual(r.lines[1].start, 2.4);
  assert.strictEqual(r.lines[1].end, 5.1);
  assert.deepStrictEqual(r.languages.map(l => [l.name, l.selected, l.params]),
    [['English (auto-generated)', true, 'CgtFTkdMSVNI'], ['Spanish', false, 'CgtTUEFOSVNI']]);
});

test('a video with no transcript gives nothing, not an error', () => {
  assert.strictEqual(T.fromPanel({}), null);
  assert.strictEqual(T.fromPanel({ actions: [{ appendContinuationItemsAction: {} }] }), null);
  assert.deepStrictEqual(T.fromJson3({}).lines, []);
  assert.deepStrictEqual(T.tracks({}), []);
  assert.strictEqual(T.transcriptParams({ contents: {} }), '');
});

test('reads caption tracks and json3', () => {
  const tracks = T.tracks(fixture('player.json'));
  assert.deepStrictEqual(tracks.map(t => [t.name, t.code, t.auto]), [['English (auto-generated)', 'en', true], ['German', 'de', false]]);
  const r = T.fromJson3(fixture('json3.json'));
  assert.deepStrictEqual(r.lines, [{ start: 1.2, end: 3.5, text: 'first line' }, { start: 4, end: 5.5, text: 'second line' }]);
});

test('finds the transcript key anywhere in the watch page answer', () => {
  assert.strictEqual(T.transcriptParams(fixture('next.json')), 'CgtkUXc0dzlXZ1hjURISQ2dOaGMzSVNBbVZ1R2dBJTNE');
  const loop = {}; loop.self = loop;
  assert.strictEqual(T.transcriptParams(loop), '');
});

test('video ids from every kind of YouTube address', () => {
  const id = 'dQw4w9WgXcQ';
  for (const u of [`https://www.youtube.com/watch?v=${id}&t=1`, `https://m.youtube.com/watch?v=${id}`, `https://www.youtube.com/shorts/${id}`,
    `https://www.youtube.com/live/${id}?si=x`, `https://youtu.be/${id}`]) assert.strictEqual(T.videoId(u), id, u);
  for (const u of ['https://www.youtube.com/', 'https://www.youtube.com/watch?v=short', 'https://evil.com/watch?v=' + id, 'nonsense',
    'https://www.youtube.com.evil.com/watch?v=' + id]) assert.strictEqual(T.videoId(u), '', u);
});

test('timestamps, text export, search and the playing line', () => {
  assert.deepStrictEqual([0, 59.9, 61, 3725].map(T.stamp), ['0:00', '0:59', '1:01', '1:02:05']);
  const lines = T.fromPanel(fixture('get_transcript.json')).lines;
  assert.strictEqual(T.asText(lines.slice(1, 3), true), '[0:02] hello and welcome to the show\n[0:05] today we talk about rockets\n');
  assert.strictEqual(T.asText(lines.slice(1, 2), false), 'hello and welcome to the show\n');
  assert.deepStrictEqual(T.search(lines, 'ROCK'), [2]);
  assert.deepStrictEqual(T.search(lines, 'the show'), [1]);
  assert.deepStrictEqual(T.search(lines, ''), [0, 1, 2, 3]);
  assert.deepStrictEqual(T.search(lines, 'zebra'), []);
  assert.strictEqual(T.lineAt(lines, 0), 0);
  assert.strictEqual(T.lineAt(lines, 5.2), 2);
  assert.strictEqual(T.lineAt(lines, 99999), 3);
  assert.strictEqual(T.lineAt(lines, -1), -1);
});

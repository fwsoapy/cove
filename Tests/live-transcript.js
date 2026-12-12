// Soft-fail live check: asks YouTube for the transcript of a few public captioned videos the same way yt-main.js does.
// YouTube sometimes refuses data-centre addresses, so a failure here is reported but never fails the build.
const T = require('../extension/core/transcript-core.js');
const VIDEOS = ['jNQXAC9IVRw', 'aqz-KE-bpKQ', 'dQw4w9WgXcQ'];
const context = { client: { clientName: 'WEB', clientVersion: '2.20251201.01.00', hl: 'en', gl: 'US' } };
const post = (path, body) => fetch(`https://www.youtube.com/youtubei/v1/${path}?prettyPrint=false`, {
  method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ context, ...body }),
}).then(r => r.json());

(async () => {
  let ok = 0;
  for (const id of VIDEOS) {
    try {
      const params = T.transcriptParams(await post('next', { videoId: id }));
      const r = params ? T.fromPanel(await post('get_transcript', { params })) : null;
      const n = r?.lines.length || 0;
      console.log(`${id}: ${n} lines${n ? `, first "${r.lines[0].text.slice(0, 40)}"` : ''}, ${r?.languages.length || 0} languages`);
      if (n) ok++;
    } catch (e) { console.log(`${id}: ${e.message}`); }
  }
  console.log(`live transcript: ${ok}/${VIDEOS.length} videos`);
})();

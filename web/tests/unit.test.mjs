// Unit tests for the browser-independent modules: node --test web/tests/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { BufferSource, BlobSource, RangeSource, openURL } from '../lib/source.js';
import { zipEntries } from '../lib/zip.js';
import { Bundle4DV } from '../lib/bundle.js';
import { parseManifest } from '../lib/manifest.js';
import { ParameterAxis } from '../lib/axis.js';
import { demuxMP4 } from '../lib/mp4.js';
import { parseOptions } from '../lib/options.js';

const FIXTURES = new URL('../../player/Tests/FourDVKitTests/Fixtures/', import.meta.url);
const fixture = (name) => readFileSync(new URL(name, FIXTURES));
const openFixture = (name) => Bundle4DV.open(new BufferSource(fixture(name)));

test('zip: mimetype first, all entries stored, stream data 64-byte aligned', async () => {
  const entries = await zipEntries(new BufferSource(fixture('synth.4dv')));
  assert.deepEqual([...entries.keys()].slice(0, 2), ['mimetype', 'manifest.json']);
  for (const [name, e] of entries) {
    assert.equal(e.method, 0, name);
    if (name.startsWith('streams/')) assert.equal(e.dataOffset % 64, 0, name);
  }
});

test('bundle: manifest and parameter axis', async () => {
  const b = await openFixture('synth.4dv');
  assert.equal(b.manifest.time.frameCount, 60);
  assert.equal(b.manifest.parameter.scale, 'log');
  assert.equal(b.axis.us.length, 5);
  assert.equal(b.manifest.poster, null);
});

test('bundle: rejects a file that is not a 4DV', async () => {
  await assert.rejects(Bundle4DV.open(new BufferSource(new Uint8Array(100))), /not a ZIP/);
});

test('manifest: rejects unknown encodings and major versions, applies defaults', () => {
  const doc = (version, encoding) => JSON.stringify({
    format: '4dv', version, time: { frame_rate: 10, frame_count: 2 }, parameter: { name: 'p' },
    video: { width: 2, height: 2, codec: 'avc1' }, streams: [{ path: 'a', value: 1, encoding }],
  });
  const m = parseManifest(doc('0.7', 'full'));
  assert.equal(m.parameter.scale, 'linear');
  assert.equal(m.parameter.interpolation, 'linear');
  assert.throws(() => parseManifest(doc('1.0', 'full')), /unsupported version/);
  assert.throws(() => parseManifest(doc('0.1', 'residual')), /encoding/);
});

test('bundle: audio track', async () => {
  const b = await openFixture('synth-audio.4dv');
  assert.deepEqual(b.manifest.audio, { path: 'audio.m4a', codec: 'mp4a' });
  const bytes = await b.audioBytes();
  assert.equal(new TextDecoder().decode(bytes.subarray(4, 8)), 'ftyp');
  assert.equal((await openFixture('synth.4dv')).audioBytes(), null);
});

test('axis: bracketing on linear, log and nearest axes', () => {
  const lin = new ParameterAxis([0, 10, 20]);
  assert.deepEqual(lin.bracket(-5), { lower: 0, upper: 1, t: 0 });
  assert.deepEqual(lin.bracket(15), { lower: 1, upper: 2, t: 0.5 });
  assert.deepEqual(lin.bracket(99), { lower: 1, upper: 2, t: 1 });
  const log = new ParameterAxis([1, 10, 100], 'log');
  const b = log.bracket(log.u(Math.sqrt(10)));
  assert.equal(b.lower, 0);
  assert.ok(Math.abs(b.t - 0.5) < 1e-12);
  const near = new ParameterAxis([0, 1], 'linear', 'nearest');
  assert.equal(near.bracket(0.4).t, 0);
  assert.equal(near.bracket(0.6).t, 1);
  assert.deepEqual(new ParameterAxis([5]).bracket(9), { lower: 0, upper: 0, t: 0 });
});

for (const [file, codec] of [['synth.4dv', /^avc1\.64/], ['synth-av1.4dv', /^av01\.0\.\d\dM\.08$/]]) {
  test(`mp4: ${file} demuxes to frames 0-59 with keyframes every 10`, async () => {
    const b = await openFixture(file);
    const track = demuxMP4(await b.streamBytes(2));
    assert.match(track.codec, codec);
    assert.deepEqual([track.width, track.height], [640, 360]);
    const frames = track.samples.map((s) => Math.round(s.time * 10));
    assert.deepEqual([...frames].sort((x, y) => x - y), Array.from({ length: 60 }, (_, i) => i));
    assert.deepEqual(track.samples.filter((s) => s.sync).map((s) => Math.round(s.time * 10)),
                     [0, 10, 20, 30, 40, 50]);
  });
}

test('source: BlobSource reads byte ranges', async () => {
  const s = new BlobSource(new Blob([new Uint8Array([1, 2, 3, 4, 5])]));
  assert.deepEqual([...(await s.read(1, 3))], [2, 3, 4]);
});

test('source: openURL uses ranges when the server supports them, else downloads', async () => {
  const bytes = fixture('synth.4dv');
  for (const ranges of [true, false]) {
    const server = createServer((req, res) => {
      const m = ranges && req.headers.range?.match(/bytes=(\d+)-(\d+)/);
      if (m) {
        const [a, b] = [Number(m[1]), Number(m[2])];
        res.writeHead(206, { 'Content-Range': `bytes ${a}-${b}/${bytes.length}` });
        res.end(bytes.subarray(a, b + 1));
      } else {
        res.end(bytes);
      }
    });
    await new Promise((r) => server.listen(0, r));
    try {
      const source = await openURL(`http://localhost:${server.address().port}/synth.4dv`);
      assert.equal(source instanceof RangeSource, ranges);
      assert.equal(source.size, bytes.length);
      assert.equal((await Bundle4DV.open(source)).manifest.time.frameCount, 60);
    } finally {
      server.close();
    }
  }
});

test('options: defaults when the query is empty', () => {
  assert.deepEqual(parseOptions(''),
                   { src: null, present: false, p: null, t: null, autoplay: false, loop: null });
});

test('options: presentation link with start values', () => {
  const o = parseOptions('?present=1&src=/files/taurus.4dv&p=12.5&t=3&autoplay=true&loop=0');
  assert.deepEqual(o, { src: '/files/taurus.4dv', present: true, p: 12.5, t: 3, autoplay: true, loop: false });
  assert.equal(parseOptions('p=-2e3').p, -2000);
  assert.equal(parseOptions('loop=yes').loop, true);
});

test('options: invalid values fall back to the defaults', () => {
  const o = parseOptions('present=maybe&p=abc&t=-1&autoplay=&loop=2');
  assert.deepEqual(o, { src: null, present: false, p: null, t: null, autoplay: false, loop: null });
  assert.equal(parseOptions('p=Infinity&t=').p, null);
  assert.equal(parseOptions('t=').t, null);
});

// Minimal MP4 (ISO-BMFF) demuxer for one video track: the sample table plus the
// decoder configuration WebCodecs needs. Handles non-fragmented files with
// avc1/avc3 (H.264) or av01 (AV1) sample entries, composition offsets and edit lists.

const view = (b) => new DataView(b.buffer, b.byteOffset, b.byteLength);
const fourcc = (b, i) => String.fromCharCode(b[i], b[i + 1], b[i + 2], b[i + 3]);

/** Child boxes of bytes[start, end): [{type, start, data (payload offset), end}]. */
function children(bytes, start = 0, end = bytes.length) {
  const v = view(bytes), out = [];
  for (let p = start; p + 8 <= end;) {
    let size = v.getUint32(p), header = 8;
    if (size === 1) { size = Number(v.getBigUint64(p + 8)); header = 16; }
    else if (size === 0) size = end - p;
    if (size < header || p + size > end) throw new Error('corrupt MP4 box');
    out.push({ type: fourcc(bytes, p + 4), start: p, data: p + header, end: p + size });
    p += size;
  }
  return out;
}

const child = (bytes, box, type) => children(bytes, box.data, box.end).find((b) => b.type === type);

/** Descend a path of box types, e.g. path(b, moov, 'mdia', 'minf', 'stbl'). */
function path(bytes, box, ...types) {
  for (const t of types) {
    box = box && child(bytes, box, t);
  }
  return box;
}

/**
 * Demux the first video track of an MP4 file.
 * @returns {codec, description, width, height, samples: [{offset, size, time, sync}]}
 *   samples are in decode order; `time` is the presentation time in seconds.
 */
export function demuxMP4(bytes) {
  const v = view(bytes);
  const moov = children(bytes).find((b) => b.type === 'moov');
  if (!moov) throw new Error('MP4 has no moov box (fragmented MP4 is not supported)');
  const trak = children(bytes, moov.data, moov.end).filter((b) => b.type === 'trak')
    .find((t) => fourcc(bytes, path(bytes, t, 'mdia', 'hdlr').data + 8) === 'vide');
  if (!trak) throw new Error('MP4 has no video track');
  const mdhd = path(bytes, trak, 'mdia', 'mdhd');
  const timescale = v.getUint32(mdhd.data + (bytes[mdhd.data] === 1 ? 20 : 12));
  const stbl = path(bytes, trak, 'mdia', 'minf', 'stbl');
  const entry = sampleEntry(bytes, child(bytes, stbl, 'stsd'));
  const samples = sampleTable(bytes, stbl);
  // Edit list: media time shown at presentation time 0 (e.g. B-frame delay).
  const shift = mediaTimeOffset(bytes, path(bytes, trak, 'edts', 'elst'));
  for (const s of samples) s.time = (s.time - shift) / timescale;
  return { ...entry, timescale, samples };
}

/** Codec string, decoder description and size from the first stsd entry. */
function sampleEntry(bytes, stsd) {
  const v = view(bytes);
  const e = children(bytes, stsd.data + 8, stsd.end)[0];
  // VisualSampleEntry: 78 bytes of fields (width at 24, height at 26), then child boxes
  const width = v.getUint16(e.data + 24), height = v.getUint16(e.data + 26);
  const boxes = children(bytes, e.data + 78, e.end);
  const payload = (type) => {
    const b = boxes.find((x) => x.type === type);
    return b && bytes.slice(b.data, b.end);
  };
  if (e.type === 'avc1' || e.type === 'avc3') {
    const avcC = payload('avcC');
    if (!avcC) throw new Error('H.264 track without avcC');
    const hex = (x) => x.toString(16).padStart(2, '0');
    return { codec: `${e.type}.${hex(avcC[1])}${hex(avcC[2])}${hex(avcC[3])}`, description: avcC,
             width, height };
  }
  if (e.type === 'av01') {
    const av1C = payload('av1C');
    if (!av1C) throw new Error('AV1 track without av1C');
    const profile = av1C[1] >> 5, level = av1C[1] & 31, tier = av1C[2] >> 7 ? 'H' : 'M';
    const bitDepth = (av1C[2] >> 6) & 1 ? ((av1C[2] >> 5) & 1 ? 12 : 10) : 8;
    return { codec: `av01.${profile}.${String(level).padStart(2, '0')}${tier}.${String(bitDepth).padStart(2, '0')}`,
             description: av1C, width, height };
  }
  throw new Error(`unsupported video codec '${e.type}'`);
}

/** Per-sample offset, size, sync flag and presentation time (media timescale). */
function sampleTable(bytes, stbl) {
  const v = view(bytes);
  const box = (t) => child(bytes, stbl, t);
  // sizes
  const stsz = box('stsz');
  const fixed = v.getUint32(stsz.data + 4), count = v.getUint32(stsz.data + 8);
  const samples = Array.from({ length: count }, (_, i) => ({
    size: fixed || v.getUint32(stsz.data + 12 + 4 * i), offset: 0, time: 0, sync: true,
  }));
  // offsets: chunks (stco / co64) filled per stsc runs
  const co = box('stco') ?? box('co64');
  const wide = co.type === 'co64';
  const nChunks = v.getUint32(co.data + 4);
  const chunkOffset = (c) => (wide ? Number(v.getBigUint64(co.data + 8 + 8 * c)) : v.getUint32(co.data + 8 + 4 * c));
  const stsc = box('stsc');
  const runs = Array.from({ length: v.getUint32(stsc.data + 4) }, (_, i) => ({
    first: v.getUint32(stsc.data + 8 + 12 * i) - 1, perChunk: v.getUint32(stsc.data + 12 + 12 * i),
  }));
  let s = 0;
  runs.forEach((r, i) => {
    const last = i + 1 < runs.length ? runs[i + 1].first : nChunks;
    for (let c = r.first; c < last && s < count; c++) {
      let off = chunkOffset(c);
      for (let k = 0; k < r.perChunk && s < count; k++, s++) {
        samples[s].offset = off;
        off += samples[s].size;
      }
    }
  });
  // decode times (stts) plus composition offsets (ctts, signed in version 1)
  forRuns(v, box('stts'), (i, delta, dts) => { samples[i].time = dts; return dts + delta; });
  const ctts = box('ctts');
  if (ctts) {
    const signed = bytes[ctts.data] === 1;
    forRuns(v, ctts, (i, off) => { samples[i].time += signed ? off | 0 : off >>> 0; return 0; });
  }
  // sync samples (stss); absent means every sample is a sync sample
  const stss = box('stss');
  if (stss) {
    samples.forEach((x) => { x.sync = false; });
    for (let i = 0, n = v.getUint32(stss.data + 4); i < n; i++) {
      samples[v.getUint32(stss.data + 8 + 4 * i) - 1].sync = true;
    }
  }
  return samples;
}

/** Call fn(sampleIndex, value, acc) over (count, value) runs of an stts/ctts box. */
function forRuns(v, box, fn) {
  let i = 0, acc = 0;
  for (let e = 0, n = v.getUint32(box.data + 4); e < n; e++) {
    const count = v.getUint32(box.data + 8 + 8 * e), value = v.getUint32(box.data + 12 + 8 * e);
    for (let k = 0; k < count; k++) acc = fn(i++, value, acc);
  }
}

/** media_time of the first non-empty edit (0 without an edit list). */
function mediaTimeOffset(bytes, elst) {
  if (!elst) return 0;
  const v = view(bytes), version = bytes[elst.data];
  const n = v.getUint32(elst.data + 4), size = version === 1 ? 20 : 12;
  for (let i = 0; i < n; i++) {
    const p = elst.data + 8 + i * size;
    const mediaTime = version === 1 ? Number(v.getBigInt64(p + 8)) : v.getInt32(p + 4);
    if (mediaTime !== -1) return mediaTime;
  }
  return 0;
}

// The 4DV manifest (manifest.json): defaults for optional keys and the checks a
// player relies on (spec sections 3 and 5). Unknown keys are ignored.

export const SUPPORTED_MAJOR = 0;
export const SUPPORTED_ENCODINGS = new Set(['full']);

/** Parse manifest JSON text, apply defaults and validate; throws on problems. */
export function parseManifest(text) {
  const m = JSON.parse(text);
  const fail = (msg) => { throw new Error(`invalid 4DV manifest: ${msg}`); };
  if (m.format !== '4dv') fail(`format is '${m.format}', expected '4dv'`);
  if (Number(String(m.version).split('.')[0]) !== SUPPORTED_MAJOR) fail(`unsupported version ${m.version}`);
  const t = m.time ?? fail('missing time'), p = m.parameter ?? fail('missing parameter');
  const v = m.video ?? fail('missing video');
  if (!(t.frame_rate > 0) || !(t.frame_count >= 1)) fail('bad time axis');
  if (!Array.isArray(m.streams) || m.streams.length === 0) fail('no streams');
  const bad = m.streams.find((s) => !SUPPORTED_ENCODINGS.has(s.encoding));
  if (bad) fail(`unsupported stream encoding '${bad.encoding}'`);
  const values = m.streams.map((s) => s.value);
  if (values.some((x, i) => i > 0 && x <= values[i - 1])) fail('stream values are not strictly increasing');
  const scale = p.scale ?? 'linear';
  if (m.audio && (m.audio.codec !== 'mp4a' || !m.audio.path)) fail(`unsupported audio ${JSON.stringify(m.audio)}`);
  if (scale === 'log' && values.some((x) => x <= 0)) fail('log scale needs positive stream values');
  return {
    version: m.version,
    time: { frameRate: t.frame_rate, frameCount: t.frame_count, label: t.label ?? 'time',
            units: t.units ?? 's', values: t.values ?? null },
    parameter: { name: p.name, units: p.units ?? '', scale,
                 interpolation: p.interpolation ?? 'linear', blendSpace: p.blend_space ?? 'display' },
    video: { width: v.width, height: v.height, codec: v.codec },
    streams: m.streams.map((s) => ({ path: s.path, value: s.value, encoding: s.encoding })),
    poster: m.poster ?? null,
    audio: m.audio ? { path: m.audio.path, codec: m.audio.codec } : null,
    metadata: m.metadata ?? {},
  };
}

// Player options from the page's URL query, e.g.
//   ?src=/files/movie.4dv&present=1&p=12.5&t=3&autoplay=1&loop=0
// Pure (no DOM) so it can be unit tested in node. Invalid values fall back to
// the defaults rather than failing, since links are typed by hand into slides.

const TRUE = new Set(['1', 'true', 'yes', 'on']);
const FALSE = new Set(['0', 'false', 'no', 'off']);

/** true / false for a recognised flag value, else `fallback` (also when absent). */
function flag(q, key, fallback) {
  const v = q.get(key)?.trim().toLowerCase();
  return TRUE.has(v) ? true : FALSE.has(v) ? false : fallback;
}

/** A finite number at least `min`, else null (absent or not a number). */
function number(q, key, min = -Infinity) {
  const s = q.get(key)?.trim();
  const x = s ? Number(s) : NaN;
  return Number.isFinite(x) && x >= min ? x : null;
}

/**
 * Parse a query string ("?a=1&b=2", with or without the "?").
 * Returns { src, present, p, t, autoplay, loop }: src is a string or null; p (slider
 * value in the parameter's units) and t (seconds) are numbers or null; loop is
 * null when not given, so the player keeps its own default.
 */
export function parseOptions(query) {
  const q = new URLSearchParams(query);
  return {
    src: q.get('src') || null,
    present: flag(q, 'present', false),
    p: number(q, 'p'),
    t: number(q, 't', 0),
    autoplay: flag(q, 'autoplay', false),
    loop: flag(q, 'loop', null),
  };
}

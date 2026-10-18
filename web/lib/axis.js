// Maps parameter values to the pair of keyframe streams to blend (spec section 5).
// "u" is the coordinate in scale space: the value itself on a linear axis,
// log10(value) on a log axis. Sliders move uniformly in u.

export class ParameterAxis {
  constructor(values, scale = 'linear', interpolation = 'linear') {
    if (!values.length) throw new Error('parameter axis needs at least one value');
    this.values = values;
    this.scale = scale;
    this.interpolation = interpolation;
    this.us = values.map((v) => this.u(v));
  }

  u(value) { return this.scale === 'log' ? Math.log10(value) : value; }
  value(u) { return this.scale === 'log' ? 10 ** u : u; }
  get uMin() { return this.us[0]; }
  get uMax() { return this.us[this.us.length - 1]; }

  /** Streams bracketing position u (clamped) and the weight of the upper one. */
  bracket(u) {
    const us = this.us, n = us.length;
    if (n === 1) return { lower: 0, upper: 0, t: 0 };
    u = Math.min(Math.max(u, us[0]), us[n - 1]);
    let k = 0;
    while (k < n - 2 && us[k + 1] <= u) k++;
    let t = (u - us[k]) / (us[k + 1] - us[k]);
    if (this.interpolation === 'nearest') t = t < 0.5 ? 0 : 1;
    return { lower: k, upper: k + 1, t };
  }

  /** Index of the keyframe stream nearest to u. */
  nearestIndex(u) {
    let best = 0;
    this.us.forEach((x, i) => { if (Math.abs(x - u) < Math.abs(this.us[best] - u)) best = i; });
    return best;
  }
}

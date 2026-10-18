// Draws mix(a, b, t) of two decoded VideoFrames into a WebGL2 canvas.

const VERTEX = `#version 300 es
out vec2 uv;
void main() {
  // full-canvas quad as a 4-vertex triangle strip
  vec2 p = vec2((gl_VertexID & 1) == 1 ? 1.0 : -1.0, (gl_VertexID & 2) == 2 ? 1.0 : -1.0);
  uv = vec2(0.5 * (p.x + 1.0), 0.5 * (1.0 - p.y));
  gl_Position = vec4(p, 0.0, 1.0);
}`;

const FRAGMENT = `#version 300 es
precision mediump float;
in vec2 uv;
uniform sampler2D a, b;
uniform float t;
uniform bool linearLight;
out vec4 color;
void main() {
  vec3 ca = texture(a, uv).rgb, cb = texture(b, uv).rgb;
  // blend_space "linear": approximate transfer function, blend, convert back
  vec3 c = linearLight ? pow(mix(pow(ca, vec3(2.2)), pow(cb, vec3(2.2)), t), vec3(1.0 / 2.2))
                       : mix(ca, cb, t);
  color = vec4(c, 1.0);
}`;

export class BlendRenderer {
  constructor(canvas) {
    const gl = canvas.getContext('webgl2', { alpha: false, preserveDrawingBuffer: true });
    if (!gl) throw new Error('WebGL2 is not available');
    this.gl = gl;
    this.program = link(gl, VERTEX, FRAGMENT);
    this.textures = [0, 1].map(() => {
      const tex = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, tex);
      for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR],
                            [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) {
        gl.texParameteri(gl.TEXTURE_2D, k, v);
      }
      return tex;
    });
    gl.useProgram(this.program);
    gl.uniform1i(gl.getUniformLocation(this.program, 'a'), 0);
    gl.uniform1i(gl.getUniformLocation(this.program, 'b'), 1);
    this.uT = gl.getUniformLocation(this.program, 't');
    this.uLinear = gl.getUniformLocation(this.program, 'linearLight');
  }

  /** Draw the blend of frames a and b (b may be null: shows a). */
  draw(a, b, t, linearLight = false) {
    const gl = this.gl;
    if (!a) return;
    [a, b ?? a].forEach((frame, i) => {
      gl.activeTexture(gl.TEXTURE0 + i);
      gl.bindTexture(gl.TEXTURE_2D, this.textures[i]);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, frame);
    });
    gl.viewport(0, 0, gl.drawingBufferWidth, gl.drawingBufferHeight);
    gl.uniform1f(this.uT, b ? t : 0);
    gl.uniform1i(this.uLinear, linearLight ? 1 : 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }

  /** RGBA of one pixel of the canvas (x, y from the top left), for tests. */
  pixel(x, y) {
    const gl = this.gl, px = new Uint8Array(4);
    gl.readPixels(x, gl.drawingBufferHeight - 1 - y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px);
    return [...px];
  }
}

function link(gl, vs, fs) {
  const p = gl.createProgram();
  for (const [type, src] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
    gl.attachShader(p, s);
  }
  gl.linkProgram(p);
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
  return p;
}

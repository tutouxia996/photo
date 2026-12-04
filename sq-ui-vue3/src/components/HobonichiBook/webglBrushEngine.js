/**
 * 日记页 WebGL 笔刷引擎（对齐 drawwebapp 思路）：
 * - 软边圆印章（fragment 按 innerThreshold 衰减）
 * - 按 radius/density 插值
 * - 当前笔画画到 FBO，松手后导出/合成，翻页不再重放印章
 */

import { getBrushPreset } from './brushPresets.js'

const VERT = `
attribute vec2 a_pos;
attribute vec2 a_uv;
varying vec2 v_uv;
void main() {
  v_uv = a_uv;
  gl_Position = vec4(a_pos, 0.0, 1.0);
}
`

const FRAG_STAMP = `
precision mediump float;
varying vec2 v_uv;
uniform vec4 u_color;
uniform float u_inner;
uniform float u_aspect;   // 1=圆，越小越扁（垂直于笔触方向压扁）
uniform float u_grain;    // 颗粒强度
uniform float u_wet;      // 水彩湿边
uniform float u_bristle;  // 油画鬃毛条纹
uniform float u_seed;     // 每戳随机种子

float hash(vec2 p) {
  return fract(sin(dot(p, vec2(127.1, 311.7)) + u_seed) * 43758.5453);
}

float noise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  float a = hash(i);
  float b = hash(i + vec2(1.0, 0.0));
  float c = hash(i + vec2(0.0, 1.0));
  float d = hash(i + vec2(1.0, 1.0));
  vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(a, b, u.x) + (c - a) * u.y * (1.0 - u.x) + (d - b) * u.x * u.y;
}

void main() {
  vec2 p = v_uv * 2.0 - 1.0;
  // 椭圆：y 方向按 aspect 拉伸后再量距离
  float asp = max(0.12, u_aspect);
  vec2 ep = vec2(p.x, p.y / asp);
  float d = length(ep);
  if (d > 1.05) discard;

  float e = 1.0 - clamp(d, 0.0, 1.0);
  float th = max(0.02, u_inner);
  float a = e < th ? (e / th) : 1.0;

  // 炭笔/颗粒：纸齿镂空
  if (u_grain > 0.01) {
    float g = noise(ep * (6.0 + u_grain * 10.0));
    float cut = mix(0.08, 0.55, clamp(u_grain * 0.55, 0.0, 1.0));
    a *= smoothstep(cut, cut + 0.35, g);
  }

  // 油画鬃毛：沿长轴方向条纹
  if (u_bristle > 0.01) {
    float stripes = abs(sin(ep.x * (9.0 + u_bristle * 14.0) + noise(ep * 3.0) * 1.5));
    a *= mix(1.0, 0.25 + 0.75 * stripes, clamp(u_bristle, 0.0, 1.0));
  }

  // 水彩湿边：边缘略浓、中心更透
  vec3 rgb = u_color.rgb;
  if (u_wet > 0.01) {
    float rim = smoothstep(0.15, 0.85, e) * (1.0 - smoothstep(0.55, 1.0, e));
    float wet = clamp(u_wet, 0.0, 1.0);
    a *= mix(1.0, 0.55 + rim * 1.1, wet * 0.85);
    a *= 0.75 + 0.25 * noise(ep * 4.0);
    rgb = mix(rgb, rgb * 0.82, rim * wet * 0.45);
  }

  if (a < 0.01) discard;
  gl_FragColor = vec4(rgb, u_color.a * a);
}
`

const FRAG_BLIT = `
precision mediump float;
varying vec2 v_uv;
uniform sampler2D u_tex;
void main() {
  gl_FragColor = texture2D(u_tex, v_uv);
}
`

function compile(gl, type, src) {
  const sh = gl.createShader(type)
  gl.shaderSource(sh, src)
  gl.compileShader(sh)
  if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
    const msg = gl.getShaderInfoLog(sh)
    gl.deleteShader(sh)
    throw new Error(msg || 'shader compile failed')
  }
  return sh
}

function link(gl, vs, fs) {
  const prog = gl.createProgram()
  gl.attachShader(prog, vs)
  gl.attachShader(prog, fs)
  gl.linkProgram(prog)
  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
    const msg = gl.getProgramInfoLog(prog)
    gl.deleteProgram(prog)
    throw new Error(msg || 'program link failed')
  }
  return prog
}

function parseColor(color) {
  const c = String(color || '#2B2A33').trim()
  if (c[0] === '#' && c.length === 7) {
    return [
      parseInt(c.slice(1, 3), 16) / 255,
      parseInt(c.slice(3, 5), 16) / 255,
      parseInt(c.slice(5, 7), 16) / 255
    ]
  }
  if (c[0] === '#' && c.length === 4) {
    return [
      parseInt(c[1] + c[1], 16) / 255,
      parseInt(c[2] + c[2], 16) / 255,
      parseInt(c[3] + c[3], 16) / 255
    ]
  }
  return [0.17, 0.16, 0.2]
}

function clampRadiusStep(radius, prev) {
  if (prev == null || prev < 0) return radius
  if (radius / prev > 1.1) return prev * 1.1
  if (radius / prev < 0.9) return prev * 0.9
  return radius
}

export class WebGLBrushEngine {
  /**
   * @param {HTMLCanvasElement} canvas 显示用 canvas（CSS 尺寸由外层控制）
   */
  constructor(canvas) {
    this.canvas = canvas
    /** @type {WebGLRenderingContext} */
    this.gl =
      canvas.getContext('webgl', {
        alpha: true,
        premultipliedAlpha: false,
        antialias: false,
        preserveDrawingBuffer: true
      }) ||
      canvas.getContext('experimental-webgl', {
        alpha: true,
        premultipliedAlpha: false,
        antialias: false,
        preserveDrawingBuffer: true
      })
    if (!this.gl) throw new Error('WebGL unavailable')

    this.cssW = 1
    this.cssH = 1
    this.dpr = 1
    this.bufW = 1
    this.bufH = 1

    this.brushId = 'pen'
    this.color = '#2B2A33'
    this.baseRadiusPx = 4
    this.prevRadius = -1
    this.drawing = false
    this.last = null
    /** @type {'full'|'stroke'} 书写时用 stroke，避免与纸面 inkRaster 叠影 */
    this.liveMode = 'full'
    /** @type {HTMLCanvasElement|null} accum 的 2D 镜像，供橡皮快速擦除 */
    this._accum2d = null
    this._accum2dDirty = true

    this._initGl()
    this.resize(1, 1, 1)
  }

  _initGl() {
    const gl = this.gl
    const vs = compile(gl, gl.VERTEX_SHADER, VERT)
    this.stampProg = link(gl, vs, compile(gl, gl.FRAGMENT_SHADER, FRAG_STAMP))
    this.blitProg = link(gl, vs, compile(gl, gl.FRAGMENT_SHADER, FRAG_BLIT))

    this.quad = gl.createBuffer()
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quad)
    // x,y,u,v — 单位方块，实际 stamp 时改 a_pos
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(16), gl.DYNAMIC_DRAW)
    this._stampVerts = new Float32Array(16)

    // 缓存 location，避免每戳 getUniformLocation（主卡顿源之一）
    this._stampLoc = {
      aPos: gl.getAttribLocation(this.stampProg, 'a_pos'),
      aUv: gl.getAttribLocation(this.stampProg, 'a_uv'),
      color: gl.getUniformLocation(this.stampProg, 'u_color'),
      inner: gl.getUniformLocation(this.stampProg, 'u_inner'),
      aspect: gl.getUniformLocation(this.stampProg, 'u_aspect'),
      grain: gl.getUniformLocation(this.stampProg, 'u_grain'),
      wet: gl.getUniformLocation(this.stampProg, 'u_wet'),
      bristle: gl.getUniformLocation(this.stampProg, 'u_bristle'),
      seed: gl.getUniformLocation(this.stampProg, 'u_seed')
    }
    this._blitLoc = {
      aPos: gl.getAttribLocation(this.blitProg, 'a_pos'),
      aUv: gl.getAttribLocation(this.blitProg, 'a_uv'),
      tex: gl.getUniformLocation(this.blitProg, 'u_tex')
    }

    this.strokeFbo = gl.createFramebuffer()
    this.strokeTex = gl.createTexture()
    this.accumTex = gl.createTexture()
    this.accumFbo = gl.createFramebuffer()
    this._exportPixels = null
    this._exportCanvas = null

    gl.disable(gl.DEPTH_TEST)
    gl.enable(gl.BLEND)
    gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
  }

  _allocTex(tex, w, h) {
    const gl = this.gl
    gl.bindTexture(gl.TEXTURE_2D, tex)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null)
  }

  resize(cssW, cssH, dpr = Math.min(2, window.devicePixelRatio || 1)) {
    this.cssW = Math.max(1, cssW)
    this.cssH = Math.max(1, cssH)
    this.dpr = Math.max(1, dpr)
    const bw = Math.max(1, Math.round(this.cssW * this.dpr))
    const bh = Math.max(1, Math.round(this.cssH * this.dpr))
    if (bw === this.bufW && bh === this.bufH) return

    this.bufW = bw
    this.bufH = bh
    this.canvas.width = bw
    this.canvas.height = bh
    this.canvas.style.width = `${this.cssW}px`
    this.canvas.style.height = `${this.cssH}px`

    this._allocTex(this.strokeTex, bw, bh)
    this._allocTex(this.accumTex, bw, bh)
    const gl = this.gl
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.strokeFbo)
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.strokeTex, 0)
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.accumFbo)
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.accumTex, 0)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)

    this._accum2d = document.createElement('canvas')
    this._accum2d.width = bw
    this._accum2d.height = bh
    this._accum2dDirty = true
    this.clearAccum()
    this.clearStroke()
    this.present()
  }

  setBrush(brushId) {
    this.brushId = brushId || 'pen'
  }

  setColor(color) {
    this.color = color || '#2B2A33'
  }

  /** 基准半径：CSS 像素 */
  setBaseRadiusPx(px) {
    this.baseRadiusPx = Math.max(1, px)
  }

  clearStroke() {
    const gl = this.gl
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.strokeFbo)
    gl.viewport(0, 0, this.bufW, this.bufH)
    gl.clearColor(0, 0, 0, 0)
    gl.clear(gl.COLOR_BUFFER_BIT)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
  }

  clearAccum() {
    const gl = this.gl
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.accumFbo)
    gl.viewport(0, 0, this.bufW, this.bufH)
    gl.clearColor(0, 0, 0, 0)
    gl.clear(gl.COLOR_BUFFER_BIT)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    if (this._accum2d) {
      const g = this._accum2d.getContext('2d')
      g.clearRect(0, 0, this._accum2d.width, this._accum2d.height)
      this._accum2dDirty = false
    }
  }

  /** 把 GL accum 同步到 2D 镜像（仅在需要时） */
  _syncAccum2d() {
    if (!this._accum2d || !this._accum2dDirty) return this._accum2d
    const gl = this.gl
    const pixels = new Uint8Array(this.bufW * this.bufH * 4)
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.accumFbo)
    gl.readPixels(0, 0, this.bufW, this.bufH, gl.RGBA, gl.UNSIGNED_BYTE, pixels)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    const g = this._accum2d.getContext('2d')
    const img = g.createImageData(this.bufW, this.bufH)
    for (let y = 0; y < this.bufH; y++) {
      const srcRow = (this.bufH - 1 - y) * this.bufW * 4
      img.data.set(pixels.subarray(srcRow, srcRow + this.bufW * 4), y * this.bufW * 4)
    }
    g.putImageData(img, 0, 0)
    this._accum2dDirty = false
    return this._accum2d
  }

  _uploadAccum2d() {
    if (!this._accum2d) return
    const gl = this.gl
    gl.bindTexture(gl.TEXTURE_2D, this.accumTex)
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1)
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, this._accum2d)
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0)
    this._accum2dDirty = false
  }

  /**
   * 把已有 ink 图像（HTMLImageElement/canvas）铺进 accum（0–1 页坐标对应整幅 canvas）
   */
  loadAccumFromImage(img) {
    if (!img) {
      this.clearAccum()
      this.present()
      return
    }
    const gl = this.gl
    gl.bindTexture(gl.TEXTURE_2D, this.accumTex)
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1)
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, img)
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0)
    // 若尺寸与 FBO 不一致，重新贴到正确尺寸
    if (img.width !== this.bufW || img.height !== this.bufH) {
      const c = document.createElement('canvas')
      c.width = this.bufW
      c.height = this.bufH
      const g = c.getContext('2d')
      g.clearRect(0, 0, c.width, c.height)
      g.drawImage(img, 0, 0, c.width, c.height)
      gl.bindTexture(gl.TEXTURE_2D, this.accumTex)
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1)
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, c)
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 0)
      if (this._accum2d) {
        const ag = this._accum2d.getContext('2d')
        ag.clearRect(0, 0, this.bufW, this.bufH)
        ag.drawImage(c, 0, 0)
        this._accum2dDirty = false
      }
    } else if (this._accum2d) {
      const ag = this._accum2d.getContext('2d')
      ag.clearRect(0, 0, this.bufW, this.bufH)
      ag.drawImage(img, 0, 0, this.bufW, this.bufH)
      this._accum2dDirty = false
    }
    this.present()
  }

  _normToPx(x, y) {
    return { x: x * this.cssW, y: y * this.cssH }
  }

  _pressureRadius(pressure) {
    const brush = getBrushPreset(this.brushId)
    const pr = Math.min(1, Math.max(0.05, pressure ?? 0.5))
    const sens = brush.pressureSize ?? 1
    const base = this.baseRadiusPx * (brush.widthMul || 1)
    let r = base - (1 - pr) * sens * base
    r = Math.max(0.8, r)
    r = clampRadiusStep(r, this.prevRadius)
    this.prevRadius = r
    return r
  }

  /**
   * @param {number} angleRad 笔触方向（屏幕坐标，0=向右）
   */
  _stamp(px, py, radiusCss, pressure, angleRad = 0, targetFbo = null, colorOverride = null) {
    const gl = this.gl
    const brush = getBrushPreset(this.brushId)
    const [r, g, b] = colorOverride || parseColor(this.color)
    let opacity = colorOverride ? 1 : (brush.opacity ?? 1)
    if (!colorOverride && brush.pressureColor) {
      const pr = Math.min(1, Math.max(0.05, pressure ?? 0.5))
      opacity *= Math.max(0.2, Math.pow(pr, 0.35 + brush.pressureColor * 0.8))
    }
    // soft → innerThreshold：soft 越大外圈越软
    const inner = colorOverride
      ? 0.35
      : brush.soft > 0.05
        ? Math.min(0.95, 0.15 + brush.soft * 0.75)
        : 0.22

    const cx = (px / this.cssW) * 2 - 1
    const cy = 1 - (py / this.cssH) * 2
    // 扁笔：沿笔触方向拉长，垂直方向压扁
    const asp = colorOverride ? 1 : Math.max(0.12, brush.aspect ?? 1)
    const along = radiusCss * (asp < 0.99 ? 1.15 / Math.sqrt(asp) : 1)
    const across = radiusCss * asp
    const hx = (along / this.cssW) * 2
    const hy = (across / this.cssH) * 2

    // 跟随方向旋转（WebGL Y 向上，屏幕角取反）
    const follow = !colorOverride && brush.followDir
    const ang = follow ? -angleRad : 0
    const cos = Math.cos(ang)
    const sin = Math.sin(ang)
    const corners = [
      [-hx, -hy, 0, 0],
      [hx, -hy, 1, 0],
      [-hx, hy, 0, 1],
      [hx, hy, 1, 1]
    ]
    const verts = this._stampVerts
    for (let i = 0; i < 4; i++) {
      const [lx, ly, u, v] = corners[i]
      verts[i * 4] = cx + lx * cos - ly * sin
      verts[i * 4 + 1] = cy + lx * sin + ly * cos
      verts[i * 4 + 2] = u
      verts[i * 4 + 3] = v
    }

    gl.bindFramebuffer(gl.FRAMEBUFFER, targetFbo || this.strokeFbo)
    gl.viewport(0, 0, this.bufW, this.bufH)
    gl.useProgram(this.stampProg)
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quad)
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, verts)

    const loc = this._stampLoc
    gl.enableVertexAttribArray(loc.aPos)
    gl.enableVertexAttribArray(loc.aUv)
    gl.vertexAttribPointer(loc.aPos, 2, gl.FLOAT, false, 16, 0)
    gl.vertexAttribPointer(loc.aUv, 2, gl.FLOAT, false, 16, 8)
    gl.uniform4f(loc.color, r, g, b, opacity)
    gl.uniform1f(loc.inner, inner)
    gl.uniform1f(loc.aspect, colorOverride ? 1 : asp)
    gl.uniform1f(loc.grain, colorOverride ? 0 : brush.grain || 0)
    gl.uniform1f(loc.wet, colorOverride ? 0 : brush.wetEdge || 0)
    gl.uniform1f(loc.bristle, colorOverride ? 0 : brush.bristle || 0)
    gl.uniform1f(loc.seed, colorOverride ? 0 : (px * 0.13 + py * 0.27 + pressure) % 1000)
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
  }

  _strokeSegment(x0, y0, p0, x1, y1, p1) {
    const brush = getBrushPreset(this.brushId)
    const dens = Math.max(0.35, 0.85 + (brush.soft || 0) * 0.55)
    const spacing = Math.max(0.55, brush.spacing || 1)
    let density = dens / spacing
    if (brush.id === 'pencil' || brush.id === 'charcoal') density *= 1.1
    if (brush.id === 'soft' || brush.id === 'watercolor') density *= 1.15
    if (brush.id === 'oil') density *= 1.05

    const r0 = this._pressureRadius(p0)
    this.prevRadius = r0
    const r1 = this._pressureRadius(p1)
    const dist = Math.hypot(x1 - x0, y1 - y0)
    const angle = Math.atan2(y1 - y0, x1 - x0)
    const refR = Math.max(0.8, (r0 + r1) / 2)
    // 间距约 0.45*半径，避免每段上百戳
    let n = Math.ceil((dist / Math.max(1.2, refR * 0.45)) * density)
    if (!Number.isFinite(n) || n < 2) n = 2
    if (n > 36) n = 36
    n = Math.floor(n)

    // 方向平滑，避免急转弯笔尖抖动
    if (this._lastAngle == null) this._lastAngle = angle
    let smoothAng = this._lastAngle
    let dAng = angle - smoothAng
    while (dAng > Math.PI) dAng -= Math.PI * 2
    while (dAng < -Math.PI) dAng += Math.PI * 2
    smoothAng += dAng * 0.45
    this._lastAngle = smoothAng

    for (let i = 0; i < n; i++) {
      const u = n === 1 ? 1 : i / (n - 1)
      let x = x0 + (x1 - x0) * u
      let y = y0 + (y1 - y0) * u
      let pr = p0 + (p1 - p0) * u
      let rad = r0 + (r1 - r0) * u
      const ang = smoothAng + dAng * (u - 0.5) * 0.3
      if (brush.enableJitter) {
        const seed = (x * 12.9898 + y * 78.233 + i) * 43758.5453
        const j = seed - Math.floor(seed)
        const pj = (brush.positionJitter || 0) * refR
        const sj = (brush.sizeJitter || 0) * refR
        // 抖动偏向垂直于笔触，更像侧锋蹭纸
        const nx = -Math.sin(ang)
        const ny = Math.cos(ang)
        const side = (j * 2 - 1) * pj
        x += nx * side + ((j * 1.7) % 1) * 2 * pj * 0.25 - pj * 0.25
        y += ny * side + ((j * 2.1) % 1) * 2 * pj * 0.25 - pj * 0.25
        rad = Math.max(0.6, rad + ((j * 2.3) % 1) * 2 * sj - sj)
      }
      this._stamp(x, y, rad, pr, ang)
    }
  }

  /** 归一化坐标 0–1 */
  beginStroke(nx, ny, pressure = 0.5) {
    this.drawing = true
    this.prevRadius = -1
    this._lastAngle = null
    this.clearStroke()
    const { x, y } = this._normToPx(nx, ny)
    this.last = { x, y, p: pressure }
    const r = this._pressureRadius(pressure)
    this._stamp(x, y, r, pressure, 0)
    this.present(this.liveMode)
  }

  moveStroke(nx, ny, pressure = 0.5, presentNow = true) {
    if (!this.drawing || !this.last) return
    const { x, y } = this._normToPx(nx, ny)
    const dist = Math.hypot(x - this.last.x, y - this.last.y)
    if (dist < 0.8) return
    this._strokeSegment(this.last.x, this.last.y, this.last.p, x, y, pressure)
    this.last = { x, y, p: pressure }
    if (presentNow) this.present(this.liveMode)
  }

  endStroke() {
    if (!this.drawing) return false
    this.drawing = false
    this.last = null
    this.prevRadius = -1
    this._lastAngle = null
    // 把 stroke 合成进 accum
    this._blitTex(this.strokeTex, this.accumFbo, true)
    this.clearStroke()
    this._accum2dDirty = true
    this.present(this.liveMode)
    return true
  }

  cancelStroke() {
    this.drawing = false
    this.last = null
    this.prevRadius = -1
    this._lastAngle = null
    this.clearStroke()
    this.present()
  }

  _blitTex(tex, targetFbo, blend) {
    const gl = this.gl
    gl.bindFramebuffer(gl.FRAMEBUFFER, targetFbo)
    gl.viewport(0, 0, this.bufW, this.bufH)
    if (!blend) {
      gl.clearColor(0, 0, 0, 0)
      gl.clear(gl.COLOR_BUFFER_BIT)
    }
    gl.useProgram(this.blitProg)
    gl.activeTexture(gl.TEXTURE0)
    gl.bindTexture(gl.TEXTURE_2D, tex)
    gl.uniform1i(this._blitLoc.tex, 0)
    if (!this._blitVerts) {
      this._blitVerts = new Float32Array([
        -1, -1, 0, 0,
        1, -1, 1, 0,
        -1, 1, 0, 1,
        1, 1, 1, 1
      ])
    }
    gl.bindBuffer(gl.ARRAY_BUFFER, this.quad)
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, this._blitVerts)
    const loc = this._blitLoc
    gl.enableVertexAttribArray(loc.aPos)
    gl.enableVertexAttribArray(loc.aUv)
    gl.vertexAttribPointer(loc.aPos, 2, gl.FLOAT, false, 16, 0)
    gl.vertexAttribPointer(loc.aUv, 2, gl.FLOAT, false, 16, 8)
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
  }

  /**
   * 显示
   * @param {'full'|'stroke'} [mode='full'] stroke=只画当前笔（纸面已有 inkRaster 时避免叠影）
   */
  present(mode = 'full') {
    const gl = this.gl
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    gl.viewport(0, 0, this.bufW, this.bufH)
    gl.clearColor(0, 0, 0, 0)
    gl.clear(gl.COLOR_BUFFER_BIT)
    if (mode !== 'stroke') this._blitTex(this.accumTex, null, true)
    this._blitTex(this.strokeTex, null, true)
  }

  /**
   * 导出 accum 为 WebP dataURL（降采样，控制体积与松笔卡顿）
   * @param {number} maxEdge
   */
  exportAccumDataUrl(maxEdge = 1024) {
    const gl = this.gl
    const need = this.bufW * this.bufH * 4
    if (!this._exportPixels || this._exportPixels.length !== need) {
      this._exportPixels = new Uint8Array(need)
    }
    if (!this._exportCanvas) {
      this._exportCanvas = document.createElement('canvas')
    }
    const src = this._exportCanvas
    src.width = this.bufW
    src.height = this.bufH
    const sctx = src.getContext('2d', { willReadFrequently: true })

    gl.bindFramebuffer(gl.FRAMEBUFFER, this.accumFbo)
    gl.readPixels(0, 0, this.bufW, this.bufH, gl.RGBA, gl.UNSIGNED_BYTE, this._exportPixels)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)

    const img = sctx.createImageData(this.bufW, this.bufH)
    const pixels = this._exportPixels
    // WebGL readPixels 原点在左下，竖直翻转
    for (let y = 0; y < this.bufH; y++) {
      const srcRow = (this.bufH - 1 - y) * this.bufW * 4
      img.data.set(pixels.subarray(srcRow, srcRow + this.bufW * 4), y * this.bufW * 4)
    }
    sctx.putImageData(img, 0, 0)

    const long = Math.max(this.bufW, this.bufH)
    if (long <= maxEdge) {
      return src.toDataURL('image/webp', 0.78)
    }
    const scale = maxEdge / long
    if (!this._exportSmall) this._exportSmall = document.createElement('canvas')
    const out = this._exportSmall
    out.width = Math.max(1, Math.round(this.bufW * scale))
    out.height = Math.max(1, Math.round(this.bufH * scale))
    out.getContext('2d').drawImage(src, 0, 0, out.width, out.height)
    return out.toDataURL('image/webp', 0.78)
  }

  /** 橡皮：在 accum 上用 ZERO / ONE_MINUS_SRC_ALPHA 软圆擦除（归一化坐标） */
  eraseAt(nx, ny, radiusNorm = 0.02) {
    const { x, y } = this._normToPx(nx, ny)
    const r = Math.max(2, radiusNorm * this.cssW)
    const gl = this.gl
    gl.enable(gl.BLEND)
    gl.blendFunc(gl.ZERO, gl.ONE_MINUS_SRC_ALPHA)
    this._stamp(x, y, r, 1, 0, this.accumFbo, [1, 1, 1])
    gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
    this._accum2dDirty = true
    this.present()
  }

  dispose() {
    const gl = this.gl
    if (!gl) return
    gl.deleteBuffer(this.quad)
    gl.deleteTexture(this.strokeTex)
    gl.deleteTexture(this.accumTex)
    gl.deleteFramebuffer(this.strokeFbo)
    gl.deleteFramebuffer(this.accumFbo)
    gl.deleteProgram(this.stampProg)
    gl.deleteProgram(this.blitProg)
  }
}

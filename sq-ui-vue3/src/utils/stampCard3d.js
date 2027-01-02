/**
 * 邮票 3D 卡片
 * 材质效果（反光 / 凹凸 / 针打）按枚开关，默认全关 → 干净平面贴图
 */
import * as THREE from 'three'

export function createStampState() {
  return {
    renderer: null,
    scene: null,
    camera: null,
    cardGroup: null,
    frontMesh: null,
    backMesh: null,
    frontTexture: null,
    backTexture: null,
    normalTexture: null,
    roughnessTexture: null,
    pinGlowTexture: null,
    envMap: null,
    lights: null,
    materialOpts: { gloss: false, emboss: false, pin: false, pinCfg: defaultPinCfg() },
    uvOn: false,
    animationFrameId: null,
    isDragging: false,
    previousMousePosition: { x: 0, y: 0 },
    targetRotation: { x: -0.22, y: 0.48 },
    initialized: false
  }
}

export const ZOOM_MIN = 0.55
export const ZOOM_MAX = 2.2
export const ZOOM_STEP = 0.09
export const CAMERA_BASE_Z = 5.6

export function defaultPinCfg() {
  return { text: '中国邮政', angle: 38, density: 0.55, phase: 0.18 }
}

/** 解析/规范化针打参数，供编辑与 3D 共用 */
export function normalizePinCfg(raw) {
  let src = raw
  if (typeof raw === 'string' && raw.trim()) {
    try {
      src = JSON.parse(raw)
    } catch {
      src = null
    }
  }
  const d = defaultPinCfg()
  if (!src || typeof src !== 'object') return { ...d }
  const angle = Number(src.angle)
  const density = Number(src.density)
  const phase = Number(src.phase)
  const text = String(src.text ?? d.text).trim().slice(0, 32)
  return {
    text: text || d.text,
    angle: Number.isFinite(angle) ? Math.min(75, Math.max(12, angle)) : d.angle,
    density: Number.isFinite(density) ? Math.min(1, Math.max(0.15, density)) : d.density,
    phase: Number.isFinite(phase) ? ((phase % 1) + 1) % 1 : d.phase
  }
}

export function serializePinCfg(cfg) {
  const n = normalizePinCfg(cfg)
  return JSON.stringify({
    text: n.text,
    angle: Math.round(n.angle),
    density: Math.round(n.density * 100) / 100,
    phase: Math.round(n.phase * 100) / 100
  })
}

export function normalizeMaterialOpts(input) {
  const src = input || {}
  const on = (v) => v === true || v === 1 || v === '1'
  return {
    gloss: on(src.gloss ?? src.fxGloss),
    emboss: on(src.emboss ?? src.fxEmboss),
    pin: on(src.pin ?? src.fxPin),
    pinCfg: normalizePinCfg(src.pinCfg ?? src.fxPinCfg)
  }
}

export function initStampCard(container, frontCanvas, backCanvas, state, config, material) {
  if (state.initialized) return false
  const width = container.clientWidth
  const height = container.clientHeight
  if (width < 8 || height < 8) return false

  state.initialized = true
  state.materialOpts = normalizeMaterialOpts(material)
  state.scene = new THREE.Scene()
  state.camera = new THREE.PerspectiveCamera(42, width / height, 0.05, 1000)
  updateZoom(state, config.zoom)

  const needLit = state.materialOpts.gloss || state.materialOpts.emboss || state.materialOpts.pin
  state.renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true, powerPreference: 'high-performance' })
  state.renderer.setSize(width, height)
  state.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2))
  state.renderer.setClearColor(0x000000, 0)
  state.renderer.outputColorSpace = THREE.SRGBColorSpace
  if (needLit) {
    state.renderer.toneMapping = THREE.ACESFilmicToneMapping
    state.renderer.toneMappingExposure = 1.02
  }
  container.appendChild(state.renderer.domElement)

  if (needLit) {
    state.envMap = createStudioEnvMap(state.renderer)
    setupLights(state, state.materialOpts)
    createMaterialMesh(state, frontCanvas, backCanvas, state.materialOpts)
  } else {
    createSimpleMesh(state, frontCanvas, backCanvas)
  }
  return true
}

export function updateZoom(state, zoom) {
  if (!state.camera) return
  state.camera.position.z = CAMERA_BASE_Z / Math.max(0.01, zoom)
  state.camera.updateProjectionMatrix()
}

function setupLights(state, opts) {
  const ambient = new THREE.AmbientLight(0xfff6ea, opts.gloss ? 0.45 : 0.7)
  const key = new THREE.DirectionalLight(0xfff2e0, opts.gloss ? 1.05 : 0.55)
  key.position.set(2.4, 3.2, 4.0)
  const fill = new THREE.DirectionalLight(0xdde8ff, 0.32)
  fill.position.set(-3.0, 1.0, 2.2)
  state.scene.add(ambient, key, fill)
  state.lights = { ambient, key, fill, skim: null }
  if (opts.gloss || opts.pin) {
    const skim = new THREE.DirectionalLight(0xffffff, 0.4)
    skim.position.set(0.2, 4.2, 1.0)
    state.scene.add(skim)
    state.lights.skim = skim
  }
}

function createStudioEnvMap(renderer) {
  const size = 256
  const c = document.createElement('canvas')
  c.width = size
  c.height = size / 2
  const ctx = c.getContext('2d')
  const g = ctx.createLinearGradient(0, 0, 0, c.height)
  g.addColorStop(0, '#f7f1e6')
  g.addColorStop(0.45, '#c8c2b6')
  g.addColorStop(0.55, '#6a655c')
  g.addColorStop(1, '#1c1914')
  ctx.fillStyle = g
  ctx.fillRect(0, 0, c.width, c.height)
  ctx.fillStyle = 'rgba(255,255,255,0.45)'
  ctx.fillRect(size * 0.18, size * 0.06, size * 0.1, size * 0.18)

  const tex = new THREE.CanvasTexture(c)
  tex.mapping = THREE.EquirectangularReflectionMapping
  tex.colorSpace = THREE.SRGBColorSpace
  tex.needsUpdate = true
  const pmrem = new THREE.PMREMGenerator(renderer)
  const env = pmrem.fromEquirectangular(tex).texture
  tex.dispose()
  pmrem.dispose()
  return env
}

function sampleLumaAlpha(data, w, h, x, y) {
  const sx = Math.min(w - 1, Math.max(0, x))
  const sy = Math.min(h - 1, Math.max(0, y))
  const i = (sy * w + sx) * 4
  const a = data[i + 3] / 255
  if (a < 0.08) return { y: 0.55, a: 0, c: 0 }
  const r = data[i]
  const g = data[i + 1]
  const b = data[i + 2]
  const yv = (0.299 * r + 0.587 * g + 0.114 * b) / 255
  const c = (Math.max(r, g, b) - Math.min(r, g, b)) / 255
  return { y: yv, a, c }
}

/**
 * 轻微凹凸：只在印刷图稿边缘生成法线，白边保持平坦，避免密密麻麻噪点
 */
function buildSoftEmbossNormalMap(sourceCanvas, strength = 0.12) {
  const w = sourceCanvas.width
  const h = sourceCanvas.height
  const sw = Math.max(48, Math.round(w / 3))
  const sh = Math.max(48, Math.round(h / 3))
  const tmp = document.createElement('canvas')
  tmp.width = sw
  tmp.height = sh
  const tctx = tmp.getContext('2d', { willReadFrequently: true })
  // 先缩小再轻模糊，去掉 JPEG/纸纹噪点
  tctx.filter = 'blur(0.9px)'
  tctx.drawImage(sourceCanvas, 0, 0, sw, sh)
  tctx.filter = 'none'
  const { data } = tctx.getImageData(0, 0, sw, sh)

  const heightMap = new Float32Array(sw * sh)
  for (let y = 0; y < sh; y++) {
    for (let x = 0; x < sw; x++) {
      const s = sampleLumaAlpha(data, sw, sh, x, y)
      // 白边/纸面 → 高度 0；只有明显彩墨才略抬起，避免 JPEG 噪点成麻点
      const ink = s.a > 0.25 && (s.c > 0.14 || s.y < 0.55) ? 1 : 0
      heightMap[y * sw + x] = ink ? (1 - s.y) * 0.4 + s.c * 0.35 : 0
    }
  }
  // 再平滑一次高度，避免颗粒
  const smooth = new Float32Array(sw * sh)
  for (let y = 0; y < sh; y++) {
    for (let x = 0; x < sw; x++) {
      let sum = 0
      let n = 0
      for (let dy = -1; dy <= 1; dy++) {
        for (let dx = -1; dx <= 1; dx++) {
          const nx = x + dx
          const ny = y + dy
          if (nx < 0 || ny < 0 || nx >= sw || ny >= sh) continue
          sum += heightMap[ny * sw + nx]
          n++
        }
      }
      smooth[y * sw + x] = sum / Math.max(1, n)
    }
  }

  const out = tctx.createImageData(sw, sh)
  const od = out.data
  const thr = 0.02
  for (let y = 0; y < sh; y++) {
    for (let x = 0; x < sw; x++) {
      const i = y * sw + x
      const p = i * 4
      const a = data[i * 4 + 3]
      if (a < 20) {
        od[p] = 128
        od[p + 1] = 128
        od[p + 2] = 255
        od[p + 3] = 0
        continue
      }
      const l = smooth[y * sw + Math.max(0, x - 1)]
      const r = smooth[y * sw + Math.min(sw - 1, x + 1)]
      const u = smooth[Math.max(0, y - 1) * sw + x]
      const d = smooth[Math.min(sh - 1, y + 1) * sw + x]
      let nx = (l - r) * strength
      let ny = (u - d) * strength
      // 平坦区强制零梯度，消灭白边麻点
      if (Math.hypot(nx, ny) < thr || smooth[i] < 0.02) {
        nx = 0
        ny = 0
      }
      let nz = 1
      const len = Math.hypot(nx, ny, nz) || 1
      nx /= len
      ny /= len
      nz /= len
      od[p] = (nx * 0.5 + 0.5) * 255
      od[p + 1] = (ny * 0.5 + 0.5) * 255
      od[p + 2] = (nz * 0.5 + 0.5) * 255
      od[p + 3] = a
    }
  }
  tctx.putImageData(out, 0, 0)
  const tex = new THREE.CanvasTexture(tmp)
  tex.colorSpace = THREE.NoColorSpace
  tex.anisotropy = 4
  tex.needsUpdate = true
  return tex
}

function buildRoughnessMap(sourceCanvas) {
  const w = sourceCanvas.width
  const h = sourceCanvas.height
  const sw = Math.max(32, Math.round(w / 2))
  const sh = Math.max(32, Math.round(h / 2))
  const tmp = document.createElement('canvas')
  tmp.width = sw
  tmp.height = sh
  const tctx = tmp.getContext('2d', { willReadFrequently: true })
  tctx.drawImage(sourceCanvas, 0, 0, sw, sh)
  const img = tctx.getImageData(0, 0, sw, sh)
  const d = img.data
  for (let i = 0; i < sw * sh; i++) {
    const p = i * 4
    if (d[p + 3] < 20) {
      d[p] = d[p + 1] = d[p + 2] = 255
      continue
    }
    const r = d[p]
    const g = d[p + 1]
    const b = d[p + 2]
    const y = (0.299 * r + 0.587 * g + 0.114 * b) / 255
    const chroma = (Math.max(r, g, b) - Math.min(r, g, b)) / 255
    let rough = 0.7
    if (chroma > 0.2 && y > 0.28 && y < 0.9) rough = 0.28
    else if (y < 0.3) rough = 0.42
    else if (y > 0.82 && chroma < 0.12) rough = 0.78
    const v = Math.round(rough * 255)
    d[p] = d[p + 1] = d[p + 2] = v
  }
  tctx.putImageData(img, 0, 0)
  const tex = new THREE.CanvasTexture(tmp)
  tex.colorSpace = THREE.NoColorSpace
  tex.needsUpdate = true
  return tex
}

/**
 * 针打微孔：斜向点阵（可调角度/疏密/相位），返回法线贴图 + 紫外荧光遮罩
 */
function buildDiagonalPinMaps(sourceCanvas, pinCfg) {
  const cfg = normalizePinCfg(pinCfg)
  const w = Math.max(96, Math.round(sourceCanvas.width / 2))
  const h = Math.max(96, Math.round(sourceCanvas.height / 2))
  const normalC = document.createElement('canvas')
  normalC.width = w
  normalC.height = h
  const nctx = normalC.getContext('2d')
  nctx.fillStyle = 'rgb(128,128,255)'
  nctx.fillRect(0, 0, w, h)

  const glowC = document.createElement('canvas')
  glowC.width = w
  glowC.height = h
  const gctx = glowC.getContext('2d')
  gctx.fillStyle = '#000'
  gctx.fillRect(0, 0, w, h)

  const mask = document.createElement('canvas')
  mask.width = w
  mask.height = h
  mask.getContext('2d').drawImage(sourceCanvas, 0, 0, w, h)
  const md = mask.getContext('2d').getImageData(0, 0, w, h).data
  const nimg = nctx.getImageData(0, 0, w, h)
  const gimg = gctx.getImageData(0, 0, w, h)
  const nd = nimg.data
  const gd = gimg.data

  const rad = (cfg.angle * Math.PI) / 180
  const cos = Math.cos(rad)
  const sin = Math.sin(rad)
  // density 越高点越密
  const spacing = Math.max(3, Math.round(14 - cfg.density * 9))
  const punchR = 1.05

  const punchAt = (x, y) => {
    const xi = x | 0
    const yi = y | 0
    if (xi < 1 || yi < 1 || xi >= w - 1 || yi >= h - 1) return
    const mi = (yi * w + xi) * 4
    if (md[mi + 3] < 40) return
    for (let dy = -2; dy <= 2; dy++) {
      for (let dx = -2; dx <= 2; dx++) {
        const dist = Math.hypot(dx, dy)
        if (dist > punchR + 0.35) continue
        const nx = xi + dx
        const ny = yi + dy
        const px = (ny * w + nx) * 4
        const t = 1 - dist / (punchR + 0.35)
        const nxv = (-dx / (punchR + 0.2)) * 0.42 * t
        const nyv = (-dy / (punchR + 0.2)) * 0.42 * t
        const nz = Math.sqrt(Math.max(0.15, 1 - nxv * nxv - nyv * nyv))
        nd[px] = (nxv * 0.5 + 0.5) * 255
        nd[px + 1] = (nyv * 0.5 + 0.5) * 255
        nd[px + 2] = (nz * 0.5 + 0.5) * 255
        nd[px + 3] = 255
        const glow = Math.round(255 * Math.min(1, t * 1.35))
        if (glow > gd[px]) {
          gd[px] = glow
          gd[px + 1] = Math.round(glow * 0.72)
          gd[px + 2] = Math.round(glow * 0.95)
          gd[px + 3] = 255
        }
      }
    }
  }

  // 把「微孔内容」画成斜向重复文字，再沿笔画采样打点
  const stencil = document.createElement('canvas')
  stencil.width = w
  stencil.height = h
  const sctx = stencil.getContext('2d')
  sctx.clearRect(0, 0, w, h)
  sctx.fillStyle = '#fff'
  sctx.textAlign = 'center'
  sctx.textBaseline = 'middle'
  const fontPx = Math.max(18, Math.round(Math.min(w, h) * (0.11 + cfg.density * 0.05)))
  sctx.font = `700 ${fontPx}px "Microsoft YaHei","PingFang SC",sans-serif`
  const lineGap = fontPx * (1.55 - cfg.density * 0.35)
  const colGap = Math.max(fontPx * 2.2, sctx.measureText(cfg.text).width + fontPx * 0.8)
  sctx.translate(w * 0.5, h * 0.5)
  sctx.rotate(rad)
  sctx.translate((cfg.phase - 0.5) * colGap, (cfg.phase - 0.5) * lineGap)
  const extent = Math.hypot(w, h) + colGap
  for (let row = -Math.ceil(extent / lineGap); row <= Math.ceil(extent / lineGap); row++) {
    for (let col = -Math.ceil(extent / colGap); col <= Math.ceil(extent / colGap); col++) {
      sctx.fillText(cfg.text, col * colGap, row * lineGap)
    }
  }
  const sd = sctx.getImageData(0, 0, w, h).data
  for (let y = 0; y < h; y += spacing) {
    for (let x = 0; x < w; x += spacing) {
      const i = (y * w + x) * 4
      if (sd[i + 3] < 40) continue
      // 笔画边缘优先，形成针打感
      const edge =
        sd[i + 3] > 80 &&
        (x === 0 ||
          y === 0 ||
          sd[((y - spacing) * w + x) * 4 + 3] < 40 ||
          sd[(y * w + (x - spacing)) * 4 + 3] < 40 ||
          sd[i + 3] < 200)
      if (edge || (x / spacing + y / spacing) % 2 === 0) {
        punchAt(x + ((y / spacing) % 2) * (spacing * 0.35), y)
      }
    }
  }

  nctx.putImageData(nimg, 0, 0)
  gctx.putImageData(gimg, 0, 0)

  const normalTex = new THREE.CanvasTexture(normalC)
  normalTex.colorSpace = THREE.NoColorSpace
  normalTex.needsUpdate = true
  const glowTex = new THREE.CanvasTexture(glowC)
  glowTex.colorSpace = THREE.SRGBColorSpace
  glowTex.needsUpdate = true
  return { normalTex, glowTex }
}

function blendNormals(aTex, bTex, pinWeight) {
  const a = aTex.image
  const b = bTex.image
  const w = a.width
  const h = a.height
  const c = document.createElement('canvas')
  c.width = w
  c.height = h
  const ctx = c.getContext('2d', { willReadFrequently: true })
  ctx.drawImage(a, 0, 0, w, h)
  const base = ctx.getImageData(0, 0, w, h)
  const pinC = document.createElement('canvas')
  pinC.width = w
  pinC.height = h
  pinC.getContext('2d').drawImage(b, 0, 0, w, h)
  const pin = pinC.getContext('2d').getImageData(0, 0, w, h)
  const bd = base.data
  const pd = pin.data
  for (let i = 0; i < w * h; i++) {
    const p = i * 4
    let bx = (bd[p] / 255) * 2 - 1
    let by = (bd[p + 1] / 255) * 2 - 1
    let bz = (bd[p + 2] / 255) * 2 - 1
    const px = (pd[p] / 255) * 2 - 1
    const py = (pd[p + 1] / 255) * 2 - 1
    const pz = (pd[p + 2] / 255) * 2 - 1
    const pinAmt = Math.hypot(px, py) > 0.05 ? pinWeight : 0
    bx = bx * (1 - pinAmt) + px * pinAmt
    by = by * (1 - pinAmt) + py * pinAmt
    bz = bz * (1 - pinAmt) + pz * pinAmt
    const len = Math.hypot(bx, by, bz) || 1
    bd[p] = ((bx / len) * 0.5 + 0.5) * 255
    bd[p + 1] = ((by / len) * 0.5 + 0.5) * 255
    bd[p + 2] = ((bz / len) * 0.5 + 0.5) * 255
  }
  ctx.putImageData(base, 0, 0)
  aTex.dispose()
  bTex.dispose()
  const tex = new THREE.CanvasTexture(c)
  tex.colorSpace = THREE.NoColorSpace
  tex.needsUpdate = true
  return tex
}

function makeColorTextures(state, frontCanvas, backCanvas) {
  state.frontTexture = new THREE.CanvasTexture(frontCanvas)
  state.backTexture = new THREE.CanvasTexture(backCanvas)
  state.frontTexture.colorSpace = THREE.SRGBColorSpace
  state.backTexture.colorSpace = THREE.SRGBColorSpace
  state.frontTexture.anisotropy = 8
  state.backTexture.anisotropy = 8
  state.frontTexture.premultiplyAlpha = true
  state.backTexture.premultiplyAlpha = true
}

function createSimpleMesh(state, frontCanvas, backCanvas) {
  const aspect = frontCanvas.width / Math.max(1, frontCanvas.height)
  const cardW = 3.2
  const cardH = cardW / aspect
  const gap = 0.002
  makeColorTextures(state, frontCanvas, backCanvas)
  const geo = new THREE.PlaneGeometry(cardW, cardH)
  const frontMat = new THREE.MeshBasicMaterial({
    map: state.frontTexture,
    transparent: true,
    alphaTest: 0.12,
    side: THREE.FrontSide,
    depthWrite: true
  })
  const backMat = new THREE.MeshBasicMaterial({
    map: state.backTexture,
    transparent: true,
    alphaTest: 0.12,
    side: THREE.FrontSide,
    depthWrite: true
  })
  const front = new THREE.Mesh(geo, frontMat)
  front.position.z = gap
  const back = new THREE.Mesh(geo, backMat)
  back.rotation.y = Math.PI
  back.position.z = -gap
  state.frontMesh = front
  state.backMesh = back
  state.cardGroup = new THREE.Group()
  state.cardGroup.add(front, back)
  state.scene.add(state.cardGroup)
}

function createMaterialMesh(state, frontCanvas, backCanvas, opts) {
  const aspect = frontCanvas.width / Math.max(1, frontCanvas.height)
  const cardW = 3.2
  const cardH = cardW / aspect
  const gap = 0.003
  makeColorTextures(state, frontCanvas, backCanvas)

  let normal = null
  // 凹凸极弱：白边平坦，只在墨色边缘有一点起伏
  if (opts.emboss) normal = buildSoftEmbossNormalMap(frontCanvas, 0.12)
  if (opts.pin) {
    const { normalTex, glowTex } = buildDiagonalPinMaps(frontCanvas, opts.pinCfg)
    state.pinGlowTexture = glowTex
    normal = normal ? blendNormals(normal, normalTex, 0.2) : normalTex
  }
  state.normalTexture = normal
  if (opts.gloss) state.roughnessTexture = buildRoughnessMap(frontCanvas)

  const geo = new THREE.PlaneGeometry(cardW, cardH)
  const frontMat = new THREE.MeshPhysicalMaterial({
    map: state.frontTexture,
    transparent: true,
    alphaTest: 0.12,
    side: THREE.FrontSide,
    depthWrite: true,
    roughness: opts.gloss ? 0.55 : 0.82,
    metalness: opts.gloss ? 0.06 : 0,
    envMap: state.envMap,
    envMapIntensity: opts.gloss ? 0.45 : 0.08,
    emissive: new THREE.Color(0x000000),
    emissiveIntensity: 0
  })
  if (normal) {
    frontMat.normalMap = normal
    // 针打略可见；凹凸仍保持一丢丢
    const ns = opts.emboss ? 0.12 : opts.pin ? 0.16 : 0.08
    frontMat.normalScale = new THREE.Vector2(ns, ns)
  }
  if (opts.pin && state.pinGlowTexture) {
    frontMat.emissiveMap = state.pinGlowTexture
  }
  if (opts.gloss) {
    frontMat.clearcoat = 0.48
    frontMat.clearcoatRoughness = 0.3
    frontMat.sheen = 0.22
    frontMat.sheenRoughness = 0.7
    frontMat.sheenColor = new THREE.Color(0xf2e6d4)
    if (state.roughnessTexture) {
      frontMat.roughnessMap = state.roughnessTexture
    }
  }

  const backMat = new THREE.MeshPhysicalMaterial({
    map: state.backTexture,
    transparent: true,
    alphaTest: 0.12,
    side: THREE.FrontSide,
    depthWrite: true,
    roughness: 0.85,
    metalness: 0,
    envMap: state.envMap,
    envMapIntensity: 0.12
  })

  const front = new THREE.Mesh(geo, frontMat)
  front.position.z = gap
  const back = new THREE.Mesh(geo.clone(), backMat)
  back.rotation.y = Math.PI
  back.position.z = -gap
  state.frontMesh = front
  state.backMesh = back
  state.cardGroup = new THREE.Group()
  state.cardGroup.add(front, back)
  state.scene.add(state.cardGroup)
}

export function bindEvents(container, state, config, onConfig) {
  const onPointerDown = (e) => {
    state.isDragging = true
    state.previousMousePosition = { x: e.clientX, y: e.clientY }
    container.setPointerCapture?.(e.pointerId)
  }
  const onPointerMove = (e) => {
    if (!state.isDragging) return
    const dx = e.clientX - state.previousMousePosition.x
    const dy = e.clientY - state.previousMousePosition.y
    state.targetRotation.y += dx * 0.008
    state.targetRotation.x += dy * 0.008
    state.targetRotation.x = Math.max(-1.1, Math.min(1.1, state.targetRotation.x))
    state.previousMousePosition = { x: e.clientX, y: e.clientY }
  }
  const onPointerUp = (e) => {
    state.isDragging = false
    try {
      container.releasePointerCapture?.(e.pointerId)
    } catch (_) {
      /* ignore */
    }
  }
  const onWheel = (e) => {
    e.preventDefault()
    const next = Math.min(
      ZOOM_MAX,
      Math.max(ZOOM_MIN, (config.zoom || 1) + (e.deltaY < 0 ? ZOOM_STEP : -ZOOM_STEP))
    )
    onConfig({ zoom: next })
    updateZoom(state, next)
  }
  const onResize = () => {
    if (!state.renderer || !state.camera) return
    const w = container.clientWidth
    const h = container.clientHeight
    if (w < 8 || h < 8) return
    state.camera.aspect = w / h
    state.camera.updateProjectionMatrix()
    state.renderer.setSize(w, h)
  }

  container.addEventListener('pointerdown', onPointerDown)
  window.addEventListener('pointermove', onPointerMove)
  window.addEventListener('pointerup', onPointerUp)
  container.addEventListener('wheel', onWheel, { passive: false })
  window.addEventListener('resize', onResize)

  return () => {
    container.removeEventListener('pointerdown', onPointerDown)
    window.removeEventListener('pointermove', onPointerMove)
    window.removeEventListener('pointerup', onPointerUp)
    container.removeEventListener('wheel', onWheel)
    window.removeEventListener('resize', onResize)
  }
}

function updateViewDependentMaterial(state) {
  const opts = state.materialOpts || {}
  if (!opts.gloss && !opts.pin) return
  const front = state.frontMesh
  if (!front?.material || !state.cardGroup) return
  const mat = front.material
  if (!mat.isMeshPhysicalMaterial) return
  if (state.uvOn) return
  const grazing = Math.min(1, Math.hypot(state.cardGroup.rotation.x, state.cardGroup.rotation.y) / 1.15)
  if (opts.gloss) {
    mat.clearcoat = 0.4 + grazing * 0.28
    mat.envMapIntensity = 0.35 + grazing * 0.35
  }
  if (opts.pin && !opts.gloss) {
    // 斜视时微孔高光稍强
    mat.envMapIntensity = 0.08 + grazing * 0.18
  }
  if (state.lights?.skim) {
    state.lights.skim.intensity = 0.25 + grazing * 0.55
    const ry = state.cardGroup.rotation.y
    state.lights.skim.position.set(Math.sin(ry * 1.2) * 3.2, 4.0, Math.cos(ry * 1.2) * 2.0)
  }
}

/** 紫外灯：压暗可见光，斜向微孔荧光更明显 */
export function setStampUvMode(state, on) {
  if (!state?.frontMesh?.material) return
  const mat = state.frontMesh.material
  if (!mat.isMeshPhysicalMaterial) return
  const enabled = !!on && !!state.materialOpts?.pin
  state.uvOn = enabled
  const lights = state.lights
  if (enabled) {
    if (lights?.ambient) {
      lights.ambient.color.setHex(0x1a1030)
      lights.ambient.intensity = 0.18
    }
    if (lights?.key) {
      lights.key.color.setHex(0x6a3cff)
      lights.key.intensity = 0.35
      lights.key.position.set(0.4, 3.8, 2.2)
    }
    if (lights?.fill) {
      lights.fill.color.setHex(0x220844)
      lights.fill.intensity = 0.12
    }
    if (lights?.skim) {
      lights.skim.color.setHex(0xaa88ff)
      lights.skim.intensity = 0.55
    }
    mat.emissive.setHex(0xb8f0ff)
    mat.emissiveIntensity = 1.35
    mat.envMapIntensity = 0.05
    mat.roughness = 0.72
    if (state.renderer) {
      state.renderer.toneMappingExposure = 0.78
      state.renderer.setClearColor(0x0a0614, 0)
    }
  } else {
    const gloss = !!state.materialOpts?.gloss
    if (lights?.ambient) {
      lights.ambient.color.setHex(0xfff6ea)
      lights.ambient.intensity = gloss ? 0.45 : 0.7
    }
    if (lights?.key) {
      lights.key.color.setHex(0xfff2e0)
      lights.key.intensity = gloss ? 1.05 : 0.55
      lights.key.position.set(2.4, 3.2, 4.0)
    }
    if (lights?.fill) {
      lights.fill.color.setHex(0xdde8ff)
      lights.fill.intensity = 0.32
    }
    if (lights?.skim) {
      lights.skim.color.setHex(0xffffff)
      lights.skim.intensity = 0.4
    }
    mat.emissive.setHex(0x000000)
    mat.emissiveIntensity = 0
    mat.envMapIntensity = gloss ? 0.45 : 0.08
    mat.roughness = gloss ? 0.55 : 0.82
    if (state.renderer) {
      state.renderer.toneMappingExposure = 1.02
      state.renderer.setClearColor(0x000000, 0)
    }
  }
}

export function animate(state, config) {
  const tick = () => {
    state.animationFrameId = requestAnimationFrame(tick)
    if (!state.renderer || !state.scene || !state.camera) return
    if (state.cardGroup) {
      state.cardGroup.rotation.x += (state.targetRotation.x - state.cardGroup.rotation.x) * 0.12
      state.cardGroup.rotation.y += (state.targetRotation.y - state.cardGroup.rotation.y) * 0.12
      if (config.autoRotate) {
        state.targetRotation.y += 0.004 * (config.rotationSpeed || 0.5)
      }
      updateViewDependentMaterial(state)
    }
    state.renderer.render(state.scene, state.camera)
  }
  tick()
}

export function disposeStampCard(container, state) {
  if (state.animationFrameId) {
    cancelAnimationFrame(state.animationFrameId)
    state.animationFrameId = null
  }
  for (const t of [
    state.frontTexture,
    state.backTexture,
    state.normalTexture,
    state.roughnessTexture,
    state.pinGlowTexture,
    state.envMap
  ]) {
    t?.dispose?.()
  }
  if (state.cardGroup) {
    state.cardGroup.traverse((obj) => {
      if (obj.geometry) obj.geometry.dispose()
      if (obj.material) {
        if (Array.isArray(obj.material)) obj.material.forEach((m) => m.dispose())
        else obj.material.dispose()
      }
    })
  }
  if (state.renderer) {
    const el = state.renderer.domElement
    state.renderer.dispose()
    if (container && el?.parentNode === container) container.removeChild(el)
  }
  Object.assign(state, createStampState())
}

/**
 * 正面直接用抠好的票面（保留透明齿孔）；
 * 背面同轮廓浅色纸，居中写入标题/志号等详情。
 */
export async function paintStampFaces(imageUrl, meta = null) {
  const img = await loadImage(imageUrl)
  const max = 1600
  const scale = Math.min(1, max / Math.max(img.width, img.height))
  const iw = Math.max(8, Math.round(img.width * scale))
  const ih = Math.max(8, Math.round(img.height * scale))

  const front = document.createElement('canvas')
  front.width = iw
  front.height = ih
  const fctx = front.getContext('2d')
  fctx.clearRect(0, 0, iw, ih)
  fctx.drawImage(img, 0, 0, iw, ih)

  const back = document.createElement('canvas')
  back.width = iw
  back.height = ih
  const bctx = back.getContext('2d')
  bctx.clearRect(0, 0, iw, ih)
  bctx.drawImage(front, 0, 0)
  bctx.globalCompositeOperation = 'source-in'
  const g = bctx.createLinearGradient(0, 0, iw, ih)
  g.addColorStop(0, '#ebe4d8')
  g.addColorStop(1, '#d4c9b8')
  bctx.fillStyle = g
  bctx.fillRect(0, 0, iw, ih)
  bctx.globalCompositeOperation = 'source-atop'
  bctx.fillStyle = 'rgba(80,60,40,0.05)'
  for (let i = 0; i < 28; i++) {
    bctx.fillRect(Math.random() * iw, Math.random() * ih, 1.5, 14)
  }
  paintBackMeta(bctx, iw, ih, meta)
  bctx.globalCompositeOperation = 'source-over'

  return { front, back }
}

function paintBackMeta(ctx, iw, ih, meta) {
  if (!meta) return
  const title = String(meta.title || '').trim() || '未命名邮票'
  const catalog = String(meta.catalogNo || '').trim()
  const year = meta.issueYear != null && meta.issueYear !== '' ? String(meta.issueYear) : ''
  const setTitle = String(meta.setTitle || '').trim()
  const sortInSet = meta.sortInSet != null ? String(meta.sortInSet) : ''
  const remark = String(meta.remark || '').trim()

  const padX = Math.max(18, Math.round(iw * 0.12))
  const padY = Math.max(20, Math.round(ih * 0.1))
  const maxW = Math.max(40, iw - padX * 2)
  const titleSize = Math.max(18, Math.min(42, Math.round(Math.min(iw, ih) * 0.085)))
  const bodySize = Math.max(13, Math.min(24, Math.round(titleSize * 0.58)))
  const titleLineH = Math.round(titleSize * 1.25)
  const bodyLineH = Math.round(bodySize * 1.4)
  const gapAfterTitle = Math.round(titleSize * 0.28)
  const gapBeforeRemark = Math.round(bodySize * 0.2)
  const fontFamily = '"Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
  const cx = iw / 2

  ctx.save()
  ctx.textAlign = 'center'
  ctx.textBaseline = 'top'

  ctx.font = `600 ${titleSize}px ${fontFamily}`
  const titleLines = wrapLines(ctx, title, maxW, 3)
  const bodyLines = []
  ctx.font = `400 ${bodySize}px ${fontFamily}`
  if (catalog) bodyLines.push(truncateToWidth(ctx, `志号  ${catalog}`, maxW))
  if (year) bodyLines.push(truncateToWidth(ctx, `年份  ${year}`, maxW))
  if (setTitle) {
    const setLine = sortInSet ? `套票  ${setTitle} · ${sortInSet}` : `套票  ${setTitle}`
    bodyLines.push(truncateToWidth(ctx, setLine, maxW))
  }
  const remarkLines = remark ? wrapLines(ctx, remark, maxW, 4) : []

  let blockH = titleLines.length * titleLineH
  if (bodyLines.length || remarkLines.length) blockH += gapAfterTitle
  blockH += bodyLines.length * bodyLineH
  if (remarkLines.length) {
    blockH += gapBeforeRemark
    blockH += remarkLines.length * bodyLineH
  }

  const usableH = Math.max(0, ih - padY * 2)
  let y = padY + Math.max(0, (usableH - blockH) / 2)

  ctx.font = `600 ${titleSize}px ${fontFamily}`
  ctx.fillStyle = 'rgba(52, 40, 28, 0.88)'
  for (const line of titleLines) {
    ctx.fillText(line, cx, y)
    y += titleLineH
  }

  if (bodyLines.length || remarkLines.length) y += gapAfterTitle

  ctx.font = `400 ${bodySize}px ${fontFamily}`
  ctx.fillStyle = 'rgba(70, 55, 40, 0.78)'
  for (const line of bodyLines) {
    ctx.fillText(line, cx, y)
    y += bodyLineH
  }

  if (remarkLines.length) {
    y += gapBeforeRemark
    ctx.fillStyle = 'rgba(70, 55, 40, 0.62)'
    for (const line of remarkLines) {
      ctx.fillText(line, cx, y)
      y += bodyLineH
    }
  }
  ctx.restore()
}

function wrapLines(ctx, text, maxW, maxLines) {
  const chars = Array.from(String(text || ''))
  if (!chars.length) return []
  const out = []
  let line = ''
  for (let i = 0; i < chars.length; i++) {
    const next = line + chars[i]
    if (ctx.measureText(next).width > maxW && line) {
      out.push(line)
      line = chars[i]
      if (out.length >= maxLines) {
        out[out.length - 1] = truncateToWidth(ctx, out[out.length - 1], maxW)
        return out
      }
    } else {
      line = next
    }
  }
  if (line) {
    if (out.length >= maxLines) {
      out[out.length - 1] = truncateToWidth(ctx, out[out.length - 1] + line, maxW)
    } else {
      out.push(truncateToWidth(ctx, line, maxW))
    }
  }
  return out
}

function truncateToWidth(ctx, text, maxW) {
  if (ctx.measureText(text).width <= maxW) return text
  const ell = '…'
  let s = text
  while (s.length > 1 && ctx.measureText(s + ell).width > maxW) {
    s = s.slice(0, -1)
  }
  return s + ell
}

function loadImage(url) {
  return new Promise((resolve, reject) => {
    const img = new Image()
    img.crossOrigin = 'anonymous'
    img.onload = () => resolve(img)
    img.onerror = () => reject(new Error('邮票图片加载失败'))
    img.src = url
  })
}

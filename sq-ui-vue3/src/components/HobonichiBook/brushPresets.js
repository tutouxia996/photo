/**
 * 日记画笔预设 —— 参数语义参考 drawwebapp（opacity / density / 压感 / 抖动），
 * 渲染用「连续丝带」：一次填充整条笔画，避免印章叠出毛毛虫。
 */

function pointPressure(p) {
  if (!p || p[2] == null || Number.isNaN(p[2])) return 0.5
  return Math.min(1, Math.max(0.05, p[2]))
}

function pressureWidthScale(pressure) {
  const pr =
    pressure == null || Number.isNaN(pressure)
      ? 0.5
      : Math.min(1, Math.max(0.05, pressure))
  return 0.4 + pr * 1.2
}

/** @typedef {{
 *  id: string
 *  label: string
 *  tip: string
 *  opacity: number
 *  pressureSize: number
 *  pressureColor: number
 *  enableJitter: boolean
 *  sizeJitter: number
 *  positionJitter: number
 *  soft: number
 *  taper: number
 *  grain: number
 *  blend: GlobalCompositeOperation
 *  widthMul: number
 *  flat: boolean
 *  aspect: number
 *  followDir: boolean
 *  wetEdge: number
 *  bristle: number
 *  spacing: number
 * }} BrushPreset */

/** @type {BrushPreset[]} */
export const BRUSH_PRESETS = [
  {
    id: 'pen',
    label: '钢笔',
    tip: '实线压感，起收笔略收尖',
    opacity: 1,
    pressureSize: 1,
    pressureColor: 0,
    enableJitter: false,
    sizeJitter: 0,
    positionJitter: 0,
    soft: 0,
    taper: 0.35,
    grain: 0,
    blend: 'source-over',
    widthMul: 1.35,
    flat: false,
    aspect: 1,
    followDir: false,
    wetEdge: 0,
    bristle: 0,
    spacing: 1
  },
  {
    id: 'pencil',
    label: '铅笔',
    tip: '细碎颗粒，叠笔变深',
    opacity: 0.55,
    pressureSize: 0.9,
    pressureColor: 0.4,
    enableJitter: true,
    sizeJitter: 0.18,
    positionJitter: 0.22,
    soft: 0.15,
    taper: 0.2,
    grain: 1,
    blend: 'source-over',
    widthMul: 1.45,
    flat: false,
    aspect: 1,
    followDir: false,
    wetEdge: 0,
    bristle: 0,
    spacing: 0.85
  },
  {
    id: 'marker',
    label: '马克笔',
    tip: '偏粗略透，压感较弱',
    opacity: 0.78,
    pressureSize: 0.25,
    pressureColor: 0,
    enableJitter: false,
    sizeJitter: 0,
    positionJitter: 0,
    soft: 0.08,
    taper: 0.08,
    grain: 0,
    blend: 'source-over',
    widthMul: 2.0,
    flat: false,
    aspect: 0.55,
    followDir: true,
    wetEdge: 0,
    bristle: 0,
    spacing: 1.1
  },
  {
    id: 'soft',
    label: '软笔',
    tip: '软边晕开，类似毛笔',
    opacity: 0.42,
    pressureSize: 1.1,
    pressureColor: 0.25,
    enableJitter: false,
    sizeJitter: 0,
    positionJitter: 0,
    soft: 0.85,
    taper: 0.45,
    grain: 0,
    blend: 'source-over',
    widthMul: 1.85,
    flat: false,
    aspect: 0.72,
    followDir: true,
    wetEdge: 0.15,
    bristle: 0,
    spacing: 0.9
  },
  {
    id: 'highlighter',
    label: '荧光笔',
    tip: '宽而匀的半透明条带',
    opacity: 0.28,
    pressureSize: 0,
    pressureColor: 0,
    enableJitter: false,
    sizeJitter: 0,
    positionJitter: 0,
    soft: 0.05,
    taper: 0,
    grain: 0,
    blend: 'source-over',
    widthMul: 3.8,
    flat: true,
    aspect: 0.35,
    followDir: true,
    wetEdge: 0,
    bristle: 0,
    spacing: 1.2
  },
  {
    id: 'watercolor',
    label: '水彩',
    tip: '半透明叠染，边缘略湿晕，压感控水量',
    opacity: 0.22,
    pressureSize: 0.7,
    pressureColor: 0.55,
    enableJitter: true,
    sizeJitter: 0.12,
    positionJitter: 0.08,
    soft: 0.92,
    taper: 0.15,
    grain: 0.35,
    blend: 'source-over',
    widthMul: 2.55,
    flat: false,
    aspect: 0.85,
    followDir: true,
    wetEdge: 0.65,
    bristle: 0,
    spacing: 0.7
  },
  {
    id: 'charcoal',
    label: '炭笔',
    tip: '粗颗粒干擦，侧锋可显方向感',
    opacity: 0.48,
    pressureSize: 1.05,
    pressureColor: 0.5,
    enableJitter: true,
    sizeJitter: 0.28,
    positionJitter: 0.35,
    soft: 0.35,
    taper: 0.12,
    grain: 1.4,
    blend: 'source-over',
    widthMul: 2.35,
    flat: false,
    aspect: 0.48,
    followDir: true,
    wetEdge: 0,
    bristle: 0.15,
    spacing: 0.75
  },
  {
    id: 'oil',
    label: '油画',
    tip: '扁笔鬃毛跟方向走，厚涂叠笔',
    opacity: 0.62,
    pressureSize: 0.55,
    pressureColor: 0.2,
    enableJitter: true,
    sizeJitter: 0.1,
    positionJitter: 0.06,
    soft: 0.28,
    taper: 0.08,
    grain: 0.55,
    blend: 'source-over',
    widthMul: 2.9,
    flat: true,
    aspect: 0.28,
    followDir: true,
    wetEdge: 0,
    bristle: 0.85,
    spacing: 0.95
  }
]

const PRESET_MAP = new Map(BRUSH_PRESETS.map((b) => [b.id, b]))

export function getBrushPreset(id) {
  return PRESET_MAP.get(id) || PRESET_MAP.get('pen')
}

function brushRand(seed, min = 0, max = 1) {
  let s = (Math.floor(Math.abs(seed) * 10000) * 9301 + 49297) % 233280
  if (s < 0) s += 233280
  return min + (s / 233280) * (max - min)
}

function parseColor(color) {
  const c = String(color || '#2B2A33').trim()
  if (c[0] === '#' && (c.length === 7 || c.length === 4)) {
    let r
    let g
    let b
    if (c.length === 4) {
      r = parseInt(c[1] + c[1], 16)
      g = parseInt(c[2] + c[2], 16)
      b = parseInt(c[3] + c[3], 16)
    } else {
      r = parseInt(c.slice(1, 3), 16)
      g = parseInt(c.slice(3, 5), 16)
      b = parseInt(c.slice(5, 7), 16)
    }
    return { r, g, b }
  }
  const m = c.match(/rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)/i)
  if (m) return { r: +m[1], g: +m[2], b: +m[3] }
  return { r: 43, g: 42, b: 51 }
}

function rgba({ r, g, b }, a) {
  return `rgba(${r},${g},${b},${Math.max(0, Math.min(1, a))})`
}

function pressureSizeScale(pressure, sensitivity) {
  if (sensitivity == null || sensitivity <= 0) return 1
  const base = pressureWidthScale(pressure)
  if (sensitivity === 1) return base
  return 1 + (base - 1) * sensitivity
}

function pressureAlphaScale(pressure, sensitivity) {
  if (!sensitivity) return 1
  const pr = pointPressure([0, 0, pressure])
  return Math.max(0.35, 1 - (1 - pr) * sensitivity * 0.5)
}

/** 弧长重采样，补齐指针采样空洞 */
function resamplePoints(pts, stepNorm) {
  if (!pts || pts.length < 2) return pts ? pts.map((p) => [...p]) : []
  const step = Math.max(1e-4, stepNorm)
  const out = [[pts[0][0], pts[0][1], pointPressure(pts[0])]]
  let carry = 0
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1]
    const b = pts[i]
    const dx = b[0] - a[0]
    const dy = b[1] - a[1]
    const dist = Math.hypot(dx, dy)
    if (dist < 1e-8) continue
    let t = step - carry
    while (t <= dist) {
      const u = t / dist
      out.push([
        a[0] + dx * u,
        a[1] + dy * u,
        pointPressure(a) + (pointPressure(b) - pointPressure(a)) * u
      ])
      t += step
    }
    carry = dist - (t - step)
    if (carry < 0) carry = 0
  }
  const last = pts[pts.length - 1]
  const tip = out[out.length - 1]
  if (!tip || Math.hypot(tip[0] - last[0], tip[1] - last[1]) > step * 0.25) {
    out.push([last[0], last[1], pointPressure(last)])
  }
  return out
}

/** 轻微平滑，减轻锯齿折线 */
function smoothPoints(pts, passes = 1) {
  if (!pts || pts.length < 3) return pts
  let cur = pts
  for (let p = 0; p < passes; p++) {
    const next = [cur[0]]
    for (let i = 1; i < cur.length - 1; i++) {
      const a = cur[i - 1]
      const b = cur[i]
      const c = cur[i + 1]
      next.push([
        (a[0] + b[0] * 2 + c[0]) / 4,
        (a[1] + b[1] * 2 + c[1]) / 4,
        (pointPressure(a) + pointPressure(b) * 2 + pointPressure(c)) / 4
      ])
    }
    next.push(cur[cur.length - 1])
    cur = next
  }
  return cur
}

function taperFactor(i, n, taper) {
  if (!taper || n < 3) return 1
  const t = Math.min(1, Math.max(0, taper))
  const edge = Math.max(1, Math.floor(n * 0.18 * t))
  if (i < edge) return 0.35 + 0.65 * (i / edge)
  if (i >= n - edge) return 0.35 + 0.65 * ((n - 1 - i) / edge)
  return 1
}

function pointWidthPx(layer, pt, W, widthScale, brush, taperMul = 1) {
  const base = (layer.width || 0.004) * widthScale * W * (brush.widthMul || 1)
  const sized = base * pressureSizeScale(pointPressure(pt), brush.pressureSize)
  return Math.max(1.1, sized * taperMul)
}

/**
 * 连续丝带：左右轮廓一次填充，不会出现圆章叠笔。
 */
function paintRibbon(g, ptsPx, widths, color, alpha) {
  if (ptsPx.length === 1) {
    g.beginPath()
    g.arc(ptsPx[0][0], ptsPx[0][1], widths[0] / 2, 0, Math.PI * 2)
    g.fillStyle = rgba(color, alpha)
    g.fill()
    return
  }

  const left = []
  const right = []
  for (let i = 0; i < ptsPx.length; i++) {
    const [x, y] = ptsPx[i]
    let tx
    let ty
    if (i === 0) {
      tx = ptsPx[1][0] - x
      ty = ptsPx[1][1] - y
    } else if (i === ptsPx.length - 1) {
      tx = x - ptsPx[i - 1][0]
      ty = y - ptsPx[i - 1][1]
    } else {
      tx = ptsPx[i + 1][0] - ptsPx[i - 1][0]
      ty = ptsPx[i + 1][1] - ptsPx[i - 1][1]
    }
    const len = Math.hypot(tx, ty) || 1
    const nx = -ty / len
    const ny = tx / len
    const hw = widths[i] / 2
    left.push([x + nx * hw, y + ny * hw])
    right.push([x - nx * hw, y - ny * hw])
  }

  g.beginPath()
  g.moveTo(left[0][0], left[0][1])
  for (let i = 1; i < left.length; i++) g.lineTo(left[i][0], left[i][1])
  for (let i = right.length - 1; i >= 0; i--) g.lineTo(right[i][0], right[i][1])
  g.closePath()
  g.fillStyle = rgba(color, alpha)
  g.fill()

  g.beginPath()
  g.arc(ptsPx[0][0], ptsPx[0][1], widths[0] / 2, 0, Math.PI * 2)
  g.arc(
    ptsPx[ptsPx.length - 1][0],
    ptsPx[ptsPx.length - 1][1],
    widths[widths.length - 1] / 2,
    0,
    Math.PI * 2
  )
  g.fill()
}

function paintGrain(g, ptsPx, widths, color, amount) {
  if (!amount || ptsPx.length < 2) return
  g.save()
  for (let i = 0; i < ptsPx.length; i++) {
    const [x, y] = ptsPx[i]
    const r = widths[i] * 0.55
    const n = 2 + Math.floor(amount * 3)
    for (let k = 0; k < n; k++) {
      const seed = i * 17.3 + k * 9.1
      const jx = brushRand(seed, -r, r)
      const jy = brushRand(seed + 1.7, -r, r)
      const rr = Math.max(0.4, brushRand(seed + 3.1, 0.35, 1.1))
      g.globalAlpha = brushRand(seed + 5.2, 0.12, 0.32) * amount
      g.fillStyle = rgba(color, 1)
      g.beginPath()
      g.arc(x + jx, y + jy, rr, 0, Math.PI * 2)
      g.fill()
    }
  }
  g.restore()
}

/**
 * 按 brush 预设绘制一条 stroke layer（坐标 0–1）。
 */
export function paintBrushStroke(g, layer, W, H, widthScale = 1) {
  if (!g || !layer || !layer.points || !layer.points.length) return
  const brush = getBrushPreset(layer.brush || 'pen')
  const color = parseColor(layer.color)
  const baseAlpha = (brush.opacity ?? 1) * (layer.opacity != null ? layer.opacity : 1)

  const refW = Math.max(W, 1)
  const basePx = (layer.width || 0.004) * widthScale * refW * (brush.widthMul || 1)
  const stepNorm = Math.max(0.0012, (basePx * 0.28) / refW)

  let pts = resamplePoints(layer.points, stepNorm)
  pts = smoothPoints(pts, brush.flat ? 1 : 2)
  if (!pts.length) return

  if (brush.enableJitter) {
    pts = pts.map((p, i) => {
      const hw = pointWidthPx(layer, p, W, widthScale, brush) / W
      const posJ = hw * (brush.positionJitter || 0)
      const sizeJ = brush.sizeJitter || 0
      const jx = brushRand(i + 0.11, -posJ, posJ)
      const jy = brushRand(i + 0.37, -posJ, posJ)
      const pr =
        pointPressure(p) * (1 + brushRand(i + 0.71, -sizeJ, sizeJ) * 0.35)
      return [p[0] + jx, p[1] + jy, Math.min(1, Math.max(0.05, pr))]
    })
  }

  const n = pts.length
  const ptsPx = pts.map((p) => [p[0] * W, p[1] * H])
  const widths = pts.map((p, i) =>
    pointWidthPx(layer, p, W, widthScale, brush, taperFactor(i, n, brush.taper))
  )

  let alpha = baseAlpha
  if (brush.pressureColor) {
    let sum = 0
    for (const p of pts) sum += pressureAlphaScale(pointPressure(p), brush.pressureColor)
    alpha *= sum / pts.length
  }

  g.save()
  g.globalCompositeOperation = brush.blend || 'source-over'

  const soft = brush.soft || 0
  if (soft > 0.05) {
    const blurPx = Math.max(0.6, (widths.reduce((a, b) => a + b, 0) / widths.length) * soft * 0.55)
    if (typeof g.filter === 'string') {
      g.filter = `blur(${blurPx.toFixed(2)}px)`
      paintRibbon(g, ptsPx, widths, color, Math.min(1, alpha * 1.15))
      g.filter = 'none'
      const core = widths.map((w) => Math.max(1, w * (1 - soft * 0.45)))
      paintRibbon(g, ptsPx, core, color, alpha)
    } else {
      paintRibbon(g, ptsPx, widths, color, alpha)
    }
  } else {
    paintRibbon(g, ptsPx, widths, color, alpha)
  }

  if (brush.grain) {
    paintGrain(g, ptsPx, widths, color, brush.grain)
  }

  g.restore()
}

/** 书写时把大跨距补成密点，减少实时预览断点 */
export function densifyStrokePoints(points, nextPoint, stepNorm = 0.003) {
  if (!points || !points.length) return [[nextPoint[0], nextPoint[1], pointPressure(nextPoint)]]
  const last = points[points.length - 1]
  const dx = nextPoint[0] - last[0]
  const dy = nextPoint[1] - last[1]
  const dist = Math.hypot(dx, dy)
  const step = Math.max(1e-4, stepNorm)
  if (dist <= step) {
    return [...points, [nextPoint[0], nextPoint[1], pointPressure(nextPoint)]]
  }
  const out = points.slice()
  const n = Math.floor(dist / step)
  for (let i = 1; i <= n; i++) {
    const u = i / (n + 1)
    out.push([
      last[0] + dx * u,
      last[1] + dy * u,
      pointPressure(last) + (pointPressure(nextPoint) - pointPressure(last)) * u
    ])
  }
  out.push([nextPoint[0], nextPoint[1], pointPressure(nextPoint)])
  return out
}

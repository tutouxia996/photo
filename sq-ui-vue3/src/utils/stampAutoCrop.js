/**
 * 邮票自动裁剪 + 歪斜矫正：
 * 1) 边框能量定位票面 AABB
 * 2) ROI 上霍夫估计倾角并旋转拉正
 * 3) 旋转后再定位，导出票面
 */

/**
 * 加载图片并按 EXIF Orientation 转正（手机横拍必需）。
 * 优先 createImageBitmap；失败再回退 Image + CSS image-orientation。
 */
async function loadImage(src) {
  // createImageBitmap 可显式按 EXIF 转正，避免 canvas 画出侧躺原图
  if (typeof createImageBitmap === 'function') {
    try {
      let blob
      if (typeof src !== 'string') {
        blob = src
      } else if (src.startsWith('blob:') || src.startsWith('data:')) {
        const res = await fetch(src)
        blob = await res.blob()
      } else {
        const res = await fetch(src)
        blob = await res.blob()
      }
      const bmp = await createImageBitmap(blob, { imageOrientation: 'from-image' })
      const canvas = document.createElement('canvas')
      canvas.width = bmp.width
      canvas.height = bmp.height
      canvas.getContext('2d').drawImage(bmp, 0, 0)
      bmp.close?.()
      // 伪装成 HTMLImageElement 够用的接口
      return canvas
    } catch {
      /* fallback below */
    }
  }
  return new Promise((resolve, reject) => {
    const img = new Image()
    // 现代浏览器对 Image 显示会应用 EXIF；drawImage 亦通常跟随
    img.decoding = 'async'
    img.onload = () => resolve(img)
    img.onerror = () => reject(new Error('图片加载失败'))
    img.src = src
  })
}

function patchTextFeatures(gray, chroma, luma, w, h, x0, y0, x1, y1) {
  const bw = Math.max(0, x1 - x0)
  const bh = Math.max(0, y1 - y0)
  if (bw < 4 || bh < 4) {
    return { paper: 0, horiz: 0, vert: 0, ink: 0, latin: 0, digit: 0 }
  }
  let paperN = 0
  let inkN = 0
  let horiz = 0
  let vert = 0
  let inkH = 0
  let inkV = 0
  let inkEdgeN = 0
  const total = bw * bh
  for (let y = y0; y < y1; y++) {
    for (let x = x0; x < x1; x++) {
      const i = y * w + x
      const Y = luma[i]
      const C = chroma[i]
      const paper = Y > 165 && C < 55
      if (paper) paperN++
      const ink = (paper && Y < 145) || (Y < 130 && C < 70)
      if (ink) inkN++
      if (x > x0 && x < x1 - 1 && y > y0 && y < y1 - 1) {
        const gx = Math.abs(gray[i + 1] - gray[i - 1])
        const gy = Math.abs(gray[i + w] - gray[i - w])
        horiz += gy
        vert += gx
        if (ink) {
          inkH += gy
          inkV += gx
          inkEdgeN++
        }
      }
    }
  }
  const edgeN = Math.max(1, (bw - 2) * (bh - 2))
  const paperF = paperN / total
  const inkF = inkN / total
  const hMean = inkEdgeN ? inkH / inkEdgeN : horiz / edgeN
  const vMean = inkEdgeN ? inkV / inkEdgeN : vert / edgeN
  const latin = paperF * inkF * (hMean / (vMean + 1e-3)) * Math.min(hMean, 40)
  const digit =
    paperF * inkF * Math.min(hMean, vMean) * (1 + (0.4 * Math.min(hMean, vMean)) / (Math.max(hMean, vMean) + 1e-3))
  return { paper: paperF, horiz: hMean, vert: vMean, ink: inkF, latin, digit }
}

/**
 * 中国邮票阅读正向：右上 CHINA、左下面值、彩稿偏上。
 * 兼容横拍「左边朝上 / 右边朝上」。
 */
function uprightStampScore(data, w, h) {
  if (w < 24 || h < 24) return -1e9
  const gray = new Float32Array(w * h)
  const luma = new Float32Array(w * h)
  const chroma = new Float32Array(w * h)
  for (let i = 0; i < w * h; i++) {
    const px = i * 4
    const r = data[px]
    const g = data[px + 1]
    const b = data[px + 2]
    const Y = 0.299 * r + 0.587 * g + 0.114 * b
    gray[i] = Y
    luma[i] = Y
    chroma[i] = Math.max(r, g, b) - Math.min(r, g, b)
  }
  const hy = Math.max(4, (h / 5) | 0)
  const hx = Math.max(4, (w / 3) | 0)
  const tl = patchTextFeatures(gray, chroma, luma, w, h, 0, 0, hx, hy)
  const tr = patchTextFeatures(gray, chroma, luma, w, h, w - hx, 0, w, hy)
  const bl = patchTextFeatures(gray, chroma, luma, w, h, 0, h - hy, hx, h)
  const br = patchTextFeatures(gray, chroma, luma, w, h, w - hx, h - hy, w, h)

  const combo = Math.sqrt(Math.max(tr.latin, 1e-3) * Math.max(bl.digit, 1e-3))
  let score =
    combo * 22 +
    tr.latin * 1.8 +
    bl.digit * 3.2 +
    br.digit * 0.8 +
    tl.vert * tl.paper * 0.015 -
    bl.latin * 6 -
    tr.digit * 3 -
    tl.latin * 2 -
    br.latin * 1.5

  const bw = Math.max(3, (w / 12) | 0)
  const leftF = patchTextFeatures(gray, chroma, luma, w, h, 0, 0, bw, h)
  const rightF = patchTextFeatures(gray, chroma, luma, w, h, w - bw, 0, w, h)
  score += leftF.vert * leftF.paper * 0.03
  score -= rightF.horiz * rightF.paper * 0.025

  const yCut = (h * 0.48) | 0
  let upperC = 0
  let lowerC = 0
  let upperInk = 0
  let lowerInk = 0
  let uN = 0
  let lN = 0
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x
      if (y < yCut) {
        upperC += chroma[i]
        if (luma[i] < 120 && chroma[i] > 25) upperInk++
        uN++
      } else {
        lowerC += chroma[i]
        if (luma[i] < 120 && chroma[i] > 25) lowerInk++
        lN++
      }
    }
  }
  upperC = uN ? upperC / uN : 0
  lowerC = lN ? lowerC / lN : 0
  score += (upperC - lowerC) * 0.7
  score += ((uN ? upperInk / uN : 0) - (lN ? lowerInk / lN : 0)) * 40

  const strip = Math.max(2, (h / 14) | 0)
  let topPaper = 0
  let botPaper = 0
  let tN = 0
  let bN = 0
  for (let y = 0; y < strip; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x
      if (luma[i] > 170 && chroma[i] < 50) topPaper++
      tN++
    }
  }
  for (let y = h - strip; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x
      if (luma[i] > 170 && chroma[i] < 50) botPaper++
      bN++
    }
  }
  score += ((bN ? botPaper / bN : 0) - (tN ? topPaper / tN : 0)) * 10

  const aspect = h / Math.max(1, w)
  if (aspect < 0.82) score -= 55 + (0.82 - aspect) * 80
  else if (aspect >= 1.05 && aspect <= 1.95) score += 12
  return score
}

function rotateCanvas90(source, turnsCW) {
  const t = ((turnsCW % 4) + 4) % 4
  if (!t) {
    const copy = document.createElement('canvas')
    copy.width = source.width
    copy.height = source.height
    copy.getContext('2d').drawImage(source, 0, 0)
    return copy
  }
  const srcW = source.width
  const srcH = source.height
  const out = document.createElement('canvas')
  if (t % 2 === 1) {
    out.width = srcH
    out.height = srcW
  } else {
    out.width = srcW
    out.height = srcH
  }
  const ctx = out.getContext('2d')
  ctx.translate(out.width / 2, out.height / 2)
  ctx.rotate((t * Math.PI) / 2)
  ctx.drawImage(source, -srcW / 2, -srcH / 2)
  return out
}

/** 在 0/90/180/270 中选阅读正向，纠正左朝上/右朝上横拍 */
function uprightStampCanvas(canvas) {
  if (!canvas || canvas.width < 24 || canvas.height < 24) return { canvas, rot: 0 }
  let best = canvas
  let bestRot = 0
  let bestScore = -1e18
  const scores = []
  for (let turns = 0; turns < 4; turns++) {
    const rotated = rotateCanvas90(canvas, turns)
    const ctx = rotated.getContext('2d', { willReadFrequently: true })
    const { data } = ctx.getImageData(0, 0, rotated.width, rotated.height)
    const score = uprightStampScore(data, rotated.width, rotated.height)
    scores.push({ turns, score, canvas: rotated })
    if (score > bestScore) {
      bestScore = score
      bestRot = turns * 90
      best = rotated
    }
  }
  scores.sort((a, b) => b.score - a.score)
  // 分差过小且原朝向接近次优时，不硬转，交给手动旋转
  if (scores[0].turns !== 0 && scores.length >= 2) {
    const lead = scores[0].score
    const second = scores[1].score
    const zero = scores.find((s) => s.turns === 0)
    if (lead - second < Math.max(2.5, Math.abs(lead) * 0.04) && zero && zero.score >= second - 1) {
      return { canvas, rot: 0 }
    }
  }
  return { canvas: best, rot: bestRot }
}

/** 把已裁好的票面按 90° 步进旋转（手动纠正朝向） */
export async function rotateCropResult(crop, turnsCW = 1) {
  if (!crop?.blob && !crop?.previewUrl) throw new Error('无可旋转票面')
  const srcUrl = crop.previewUrl || URL.createObjectURL(crop.blob)
  const revokeSrc = !crop.previewUrl
  try {
    const img = await loadImage(srcUrl)
    const canvas = document.createElement('canvas')
    canvas.width = img.width
    canvas.height = img.height
    canvas.getContext('2d').drawImage(img, 0, 0)
    const rotated = rotateCanvas90(canvas, turnsCW)
    const out = normalizeStampCanvasSize(rotated, 1600)
    const asPng = !!(crop.hasTransparent || (crop.blob?.type || '').includes('png'))
    const blob = await new Promise((resolve, reject) => {
      out.toBlob(
        (b) => (b ? resolve(b) : reject(new Error('旋转导出失败'))),
        asPng ? 'image/png' : 'image/jpeg',
        asPng ? undefined : 0.93
      )
    })
    if (crop.previewUrl) URL.revokeObjectURL(crop.previewUrl)
    crop.blob = blob
    crop.previewUrl = URL.createObjectURL(blob)
    crop.width = out.width
    crop.height = out.height
    crop.hasTransparent = asPng
    crop.orientationFixed = true
    crop.manualCorrected = false
    crop.pendingQuad = null
    if (asPng && crop.sourceName && !/\.png$/i.test(crop.sourceName)) {
      crop.sourceName = crop.sourceName.replace(/\.[^.]+$/, '') + '.png'
    }
    return crop
  } finally {
    if (revokeSrc) URL.revokeObjectURL(srcUrl)
  }
}

function isPaper(r, g, b) {
  const y = 0.299 * r + 0.587 * g + 0.114 * b
  const chroma = Math.max(r, g, b) - Math.min(r, g, b)
  return y > 150 && chroma < 75
}

function isSkin(r, g, b) {
  if (isPaper(r, g, b)) return false
  const max = Math.max(r, g, b)
  const min = Math.min(r, g, b)
  const chroma = max - min
  const y = 0.299 * r + 0.587 * g + 0.114 * b
  if (y >= 200) return false

  const rgbSkin =
    r > 95 &&
    g > 40 &&
    b > 20 &&
    r > g &&
    r > b &&
    chroma > 38 &&
    Math.abs(r - g) > 15 &&
    y < 195

  const cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
  const cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
  const ycbcrSkin =
    y > 55 && y < 190 && cb > 85 && cb < 125 && cr > 140 && cr < 172 && chroma > 42

  return rgbSkin || ycbcrSkin
}

function buildIntegral(values, w, h) {
  const stride = w + 1
  const ii = new Float64Array(stride * (h + 1))
  for (let y = 1; y <= h; y++) {
    let row = 0
    const yBase = (y - 1) * w
    const iiBase = y * stride
    const iiPrev = (y - 1) * stride
    for (let x = 1; x <= w; x++) {
      row += values[yBase + (x - 1)]
      ii[iiBase + x] = ii[iiPrev + x] + row
    }
  }
  return ii
}

function rectSum(ii, w, x0, y0, x1, y1) {
  const h = ii.length / (w + 1) - 1
  x0 = Math.max(0, x0 | 0)
  y0 = Math.max(0, y0 | 0)
  x1 = Math.min(w, x1 | 0)
  y1 = Math.min(h, y1 | 0)
  if (x1 <= x0 || y1 <= y0) return 0
  const s = w + 1
  return ii[y1 * s + x1] - ii[y0 * s + x1] - ii[y1 * s + x0] + ii[y0 * s + x0]
}

function samplePixel(data, srcW, srcH, x, y) {
  const sx = Math.min(srcW - 1, Math.max(0, Math.round(x)))
  const sy = Math.min(srcH - 1, Math.max(0, Math.round(y)))
  const i = (sy * srcW + sx) * 4
  return [data[i], data[i + 1], data[i + 2]]
}

function buildAnalysisMaps(data, w, h, analyzeMax = 640) {
  const scale = Math.min(1, analyzeMax / Math.max(w, h))
  const aw = Math.max(32, Math.round(w * scale))
  const ah = Math.max(32, Math.round(h * scale))
  const gray = new Float32Array(aw * ah)
  const edge = new Float32Array(aw * ah)
  const skin = new Float32Array(aw * ah)
  const chromaArr = new Float32Array(aw * ah)

  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      const [r, g, b] = samplePixel(data, w, h, x / scale, y / scale)
      const idx = y * aw + x
      gray[idx] = 0.299 * r + 0.587 * g + 0.114 * b
      chromaArr[idx] = Math.max(r, g, b) - Math.min(r, g, b)
      skin[idx] = isSkin(r, g, b) ? 1 : 0
    }
  }

  let edgeMax = 1e-6
  for (let y = 1; y < ah - 1; y++) {
    for (let x = 1; x < aw - 1; x++) {
      const idx = y * aw + x
      const gx = gray[idx + 1] - gray[idx - 1]
      const gy = gray[idx + aw] - gray[idx - aw]
      const e = Math.hypot(gx, gy)
      edge[idx] = e
      if (e > edgeMax) edgeMax = e
    }
  }
  for (let i = 0; i < edge.length; i++) edge[i] /= edgeMax

  return { scale, aw, ah, gray, edge, skin, chromaArr }
}

function findBestRect(edge, skin, chromaArr, aw, ah, opts = {}) {
  const coverLo = opts.coverLo ?? 0.06
  const coverHi = opts.coverHi ?? 0.55
  const fracLo = opts.fracLo ?? 0.14
  const fracHi = opts.fracHi ?? 0.5
  const minSeed = Math.max(16, Math.floor(Math.min(aw, ah) * (opts.minSeedRatio ?? 0.15)))

  const ei = buildIntegral(edge, aw, ah)
  const si = buildIntegral(skin, aw, ah)
  const ci = buildIntegral(chromaArr, aw, ah)

  let best = null
  const aspects = []
  for (let i = 0; i < 10; i++) aspects.push(0.72 + (1.4 - 0.72) * (i / 9))
  const fracs = []
  for (let i = 0; i < 14; i++) fracs.push(fracLo + (fracHi - fracLo) * (i / 13))

  for (const aspect of aspects) {
    for (const frac of fracs) {
      const bw = Math.floor(Math.min(aw, ah) * frac)
      const bh = Math.floor(bw / aspect)
      if (bh < minSeed || bw < minSeed || bw >= aw || bh >= ah) continue
      const cover = (bw * bh) / (aw * ah)
      if (cover < coverLo || cover > coverHi) continue
      const step = Math.max(5, Math.floor(bw / 7))
      for (let y0 = 0; y0 <= ah - bh; y0 += step) {
        for (let x0 = 0; x0 <= aw - bw; x0 += step) {
          const x1 = x0 + bw
          const y1 = y0 + bh
          const t = Math.max(2, Math.floor(bw / 20))
          const ix0 = x0 + t
          const iy0 = y0 + t
          const ix1 = x1 - t
          const iy1 = y1 - t
          if (ix1 <= ix0 || iy1 <= iy0) continue

          const outer = rectSum(ei, aw, x0, y0, x1, y1)
          const inner = rectSum(ei, aw, ix0, iy0, ix1, iy1)
          const borderArea = bw * bh - (ix1 - ix0) * (iy1 - iy0)
          const borderE = (outer - inner) / Math.max(1, borderArea)
          const innerArea = Math.max(1, (ix1 - ix0) * (iy1 - iy0))
          const skinIn = rectSum(si, aw, ix0, iy0, ix1, iy1) / innerArea
          const chromaIn = rectSum(ci, aw, ix0, iy0, ix1, iy1) / innerArea
          if (skinIn > 0.45 || borderE < 0.08) continue

          const cx = (x0 + x1) / 2 / aw
          const cy = (y0 + y1) / 2 / ah
          const center = 1 - Math.hypot(cx - 0.5, cy - 0.5)
          const score =
            borderE *
            (1 + 0.5 * center) *
            (0.6 + 0.4 * Math.min(1, chromaIn / 40)) *
            (1 - skinIn)

          if (!best || score > best.score) {
            best = { score, x0, y0, x1, y1, borderE }
          }
        }
      }
    }
  }
  return best
}

function expandAndTrim(best, si, aw, ah, padRatio = 0.22) {
  let { x0, y0, x1, y1 } = best
  const seedW = x1 - x0
  const seedH = y1 - y0
  const padX = Math.round(seedW * padRatio)
  const padY = Math.round(seedH * padRatio)
  x0 = Math.max(0, x0 - padX)
  y0 = Math.max(0, y0 - padY)
  x1 = Math.min(aw, x1 + padX)
  y1 = Math.min(ah, y1 + padY)

  const guardX = Math.round(seedW * 0.1)
  const guardY = Math.round(seedH * 0.1)
  const limX0 = Math.max(0, best.x0 - guardX)
  const limY0 = Math.max(0, best.y0 - guardY)
  const limX1 = Math.min(aw, best.x1 + guardX)
  const limY1 = Math.min(ah, best.y1 + guardY)

  while (x0 < limX0) {
    const sk = rectSum(si, aw, x0, y0, x0 + 2, y1) / Math.max(1, 2 * (y1 - y0))
    if (sk < 0.58) break
    x0++
  }
  while (x1 > limX1) {
    const sk = rectSum(si, aw, x1 - 2, y0, x1, y1) / Math.max(1, 2 * (y1 - y0))
    if (sk < 0.58) break
    x1--
  }
  while (y0 < limY0) {
    const sk = rectSum(si, aw, x0, y0, x1, y0 + 2) / Math.max(1, 2 * (x1 - x0))
    if (sk < 0.58) break
    y0++
  }
  while (y1 > limY1) {
    const sk = rectSum(si, aw, x0, y1 - 2, x1, y1) / Math.max(1, 2 * (x1 - x0))
    if (sk < 0.58) break
    y1--
  }

  return { x0, y0, x1, y1 }
}

/**
 * @returns {{x:number,y:number,w:number,h:number}}
 */
export function detectStampRect(data, w, h) {
  const maps = buildAnalysisMaps(data, w, h, 640)
  const { scale, aw, ah, edge, skin, chromaArr } = maps
  const best = findBestRect(edge, skin, chromaArr, aw, ah)

  if (!best) {
    return {
      x: Math.floor(w * 0.18),
      y: Math.floor(h * 0.18),
      w: Math.floor(w * 0.64),
      h: Math.floor(h * 0.64)
    }
  }

  const si = buildIntegral(skin, aw, ah)
  const box = expandAndTrim(best, si, aw, ah, 0.22)
  const rx0 = Math.max(0, Math.floor(box.x0 / scale))
  const ry0 = Math.max(0, Math.floor(box.y0 / scale))
  const rx1 = Math.min(w, Math.ceil(box.x1 / scale))
  const ry1 = Math.min(h, Math.ceil(box.y1 / scale))

  return {
    x: rx0,
    y: ry0,
    w: Math.max(8, rx1 - rx0),
    h: Math.max(8, ry1 - ry0)
  }
}

/** 票面主体像素（纸面/印刷，排除肤色与填充色） */
function isStampBody(r, g, b) {
  if (isSkin(r, g, b)) return false
  if (Math.abs(r - 236) < 18 && Math.abs(g - 232) < 18 && Math.abs(b - 224) < 18) return false
  if (r + g + b < 70) return false
  const y = 0.299 * r + 0.587 * g + 0.114 * b
  const chroma = Math.max(r, g, b) - Math.min(r, g, b)
  if (isPaper(r, g, b)) return true
  return chroma > 28 && y > 40 && y < 210
}

/** 印刷色框（朱红/彩色边框），比整枚票面轮廓更适合估倾角 */
function isPrintFrame(r, g, b) {
  const y = 0.299 * r + 0.587 * g + 0.114 * b
  const chroma = Math.max(r, g, b) - Math.min(r, g, b)
  if (chroma < 40 || y < 45 || y > 175) return false
  // 偏红边框（常见）或其它高饱和印刷色
  if (r > g + 12 && r > 90) return true
  if (chroma > 55 && y < 160) return true
  return false
}

function listComponents(mask, aw, ah, minPixels = 80) {
  const visited = new Uint8Array(mask.length)
  const qx = new Int32Array(mask.length)
  const qy = new Int32Array(mask.length)
  const comps = []

  for (let sy = 0; sy < ah; sy++) {
    for (let sx = 0; sx < aw; sx++) {
      const sidx = sy * aw + sx
      if (!mask[sidx] || visited[sidx]) continue
      let head = 0
      let tail = 0
      qx[tail] = sx
      qy[tail] = sy
      tail++
      visited[sidx] = 1
      const xs = []
      const ys = []
      while (head < tail) {
        const cx = qx[head]
        const cy = qy[head]
        head++
        xs.push(cx)
        ys.push(cy)
        for (let dy = -1; dy <= 1; dy++) {
          for (let dx = -1; dx <= 1; dx++) {
            if (!dx && !dy) continue
            const nx = cx + dx
            const ny = cy + dy
            if (nx < 0 || ny < 0 || nx >= aw || ny >= ah) continue
            const nidx = ny * aw + nx
            if (!mask[nidx] || visited[nidx]) continue
            visited[nidx] = 1
            qx[tail] = nx
            qy[tail] = ny
            tail++
          }
        }
      }
      if (xs.length >= minPixels) comps.push({ xs, ys, n: xs.length })
    }
  }
  return comps
}

/** 真闭运算：膨胀后再腐蚀，避免只膨胀把倾斜票面糊成轴对齐大块 */
function morphClose(mask, aw, ah, radius = 2) {
  const dil = new Uint8Array(mask.length)
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      let v = 0
      for (let dy = -radius; dy <= radius && !v; dy++) {
        for (let dx = -radius; dx <= radius; dx++) {
          const nx = x + dx
          const ny = y + dy
          if (nx < 0 || ny < 0 || nx >= aw || ny >= ah) continue
          if (mask[ny * aw + nx]) {
            v = 1
            break
          }
        }
      }
      dil[y * aw + x] = v
    }
  }
  const out = new Uint8Array(mask.length)
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      let ok = 1
      for (let dy = -radius; dy <= radius && ok; dy++) {
        for (let dx = -radius; dx <= radius; dx++) {
          const nx = x + dx
          const ny = y + dy
          if (nx < 0 || ny < 0 || nx >= aw || ny >= ah || !dil[ny * aw + nx]) {
            ok = 0
            break
          }
        }
      }
      out[y * aw + x] = ok
    }
  }
  return out
}

/** 填补连通域内部孔洞，得到实心票面，便于 OBB 估倾角 */
function fillComponentHoles(comp, aw, ah) {
  const fg = new Uint8Array(aw * ah)
  for (let i = 0; i < comp.n; i++) fg[comp.ys[i] * aw + comp.xs[i]] = 1

  const reach = new Uint8Array(aw * ah)
  const qx = new Int32Array(aw * ah)
  const qy = new Int32Array(aw * ah)
  let head = 0
  let tail = 0
  const push = (x, y) => {
    const i = y * aw + x
    if (fg[i] || reach[i]) return
    reach[i] = 1
    qx[tail] = x
    qy[tail] = y
    tail++
  }
  for (let x = 0; x < aw; x++) {
    push(x, 0)
    push(x, ah - 1)
  }
  for (let y = 0; y < ah; y++) {
    push(0, y)
    push(aw - 1, y)
  }
  while (head < tail) {
    const cx = qx[head]
    const cy = qy[head]
    head++
    const nbs = [
      [cx - 1, cy],
      [cx + 1, cy],
      [cx, cy - 1],
      [cx, cy + 1]
    ]
    for (const [nx, ny] of nbs) {
      if (nx < 0 || ny < 0 || nx >= aw || ny >= ah) continue
      push(nx, ny)
    }
  }

  const xs = []
  const ys = []
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      const i = y * aw + x
      if (!reach[i]) {
        xs.push(x)
        ys.push(y)
      }
    }
  }
  return { xs, ys, n: xs.length }
}

function minAreaRectFromPoints(xs, ys, stepDeg = 0.5) {
  const n = xs.length
  if (n < 20) return null
  let meanX = 0
  let meanY = 0
  for (let i = 0; i < n; i++) {
    meanX += xs[i]
    meanY += ys[i]
  }
  meanX /= n
  meanY /= n

  let best = null
  for (let deg = -45; deg <= 45; deg += stepDeg) {
    const rad = (deg * Math.PI) / 180
    const c = Math.cos(rad)
    const s = Math.sin(rad)
    let minU = Infinity
    let maxU = -Infinity
    let minV = Infinity
    let maxV = -Infinity
    for (let i = 0; i < n; i++) {
      const dx = xs[i] - meanX
      const dy = ys[i] - meanY
      const u = dx * c + dy * s
      const v = -dx * s + dy * c
      if (u < minU) minU = u
      if (u > maxU) maxU = u
      if (v < minV) minV = v
      if (v > maxV) maxV = v
    }
    const bw = maxU - minU
    const bh = maxV - minV
    const area = bw * bh
    const aspect = bw / Math.max(1e-6, bh)
    if (aspect < 0.45 || aspect > 2.2) continue
    if (!best || area < best.area) {
      best = { area, deg, minU, maxU, minV, maxV, c, s, meanX, meanY, bw, bh }
    }
  }
  return best
}

export function orderQuadStable(pts) {
  const p = pts.slice()
  const sum = (q) => q.x + q.y
  const diff = (q) => q.y - q.x
  let tl = p[0]
  let br = p[0]
  let tr = p[0]
  let bl = p[0]
  for (const q of p) {
    if (sum(q) < sum(tl)) tl = q
    if (sum(q) > sum(br)) br = q
    if (diff(q) < diff(tr)) tr = q
    if (diff(q) > diff(bl)) bl = q
  }
  return [tl, tr, br, bl].map((q) => ({ x: q.x, y: q.y }))
}

/** AABB / 带倾角的矩形 → 四角（原图像素，顺序 TL TR BR BL） */
export function quadFromBBox(x1, y1, x2, y2, angleDeg = 0) {
  const xa = Math.min(x1, x2)
  const ya = Math.min(y1, y2)
  const xb = Math.max(x1, x2)
  const yb = Math.max(y1, y2)
  const cx = (xa + xb) / 2
  const cy = (ya + yb) / 2
  const hw = (xb - xa) / 2
  const hh = (yb - ya) / 2
  const rad = ((Number(angleDeg) || 0) * Math.PI) / 180
  const c = Math.cos(rad)
  const s = Math.sin(rad)
  const local = [
    [-hw, -hh],
    [hw, -hh],
    [hw, hh],
    [-hw, hh]
  ]
  return orderQuadStable(
    local.map(([u, v]) => ({
      x: cx + u * c - v * s,
      y: cy + u * s + v * c
    }))
  )
}

function cloneQuad(quad) {
  return (quad || []).map((p) => ({ x: Number(p.x), y: Number(p.y) }))
}

/**
 * 按原图四角透视矫正并导出 JPEG
 * @param {File|Blob|string} fileOrUrl
 * @param {{x:number,y:number}[]} quadNatural 原图像素坐标
 */
export async function applyManualQuadCrop(fileOrUrl, quadNatural, opts = {}) {
  const maxEdge = opts.maxEdge ?? 3200
  let objectUrl = null
  let src = fileOrUrl
  if (typeof fileOrUrl !== 'string') {
    objectUrl = URL.createObjectURL(fileOrUrl)
    src = objectUrl
  }
  try {
    const img = await loadImage(src)
    const scale = Math.min(1, maxEdge / Math.max(img.width, img.height))
    const w = Math.max(8, Math.round(img.width * scale))
    const h = Math.max(8, Math.round(img.height * scale))
    const canvas = document.createElement('canvas')
    canvas.width = w
    canvas.height = h
    const ctx = canvas.getContext('2d', { willReadFrequently: true })
    ctx.drawImage(img, 0, 0, w, h)
    const quad = orderQuadStable(cloneQuad(quadNatural)).map((p) => ({
      x: p.x * scale,
      y: p.y * scale
    }))
    const warped = warpStampByQuad(canvas, quad)
    if (!warped?.canvas) throw new Error('透视矫正失败')
    const cut = cutoutStampOnBlack(warped.canvas)
    const uprighted = uprightStampCanvas(cut.canvas || warped.canvas)
    const out = normalizeStampCanvasSize(uprighted.canvas, opts.longEdge ?? 1600)
    const asPng = !!cut.hasTransparent
    const blob = await new Promise((resolve, reject) => {
      out.toBlob(
        (b) => (b ? resolve(b) : reject(new Error('导出失败'))),
        asPng ? 'image/png' : 'image/jpeg',
        asPng ? undefined : 0.93
      )
    })
    return {
      blob,
      width: out.width,
      height: out.height,
      angle: (warped.angle || 0) + (uprighted.rot || 0),
      previewUrl: URL.createObjectURL(blob),
      hasTransparent: asPng,
      manualCorrected: true
    }
  } finally {
    if (objectUrl) URL.revokeObjectURL(objectUrl)
  }
}

/** 稳健直线：ax + by + c = 0；vertical 时拟合 x = m y + b */
function fitEdgeLine(points, vertical) {
  if (!points || points.length < 10) return null
  let a = points.map((p) => (vertical ? p.y : p.x))
  let b = points.map((p) => (vertical ? p.x : p.y))
  let m = 0
  let intercept = 0
  for (let iter = 0; iter < 4; iter++) {
    const n = a.length
    if (n < 8) return null
    let sumA = 0
    let sumB = 0
    let sumAA = 0
    let sumAB = 0
    for (let i = 0; i < n; i++) {
      sumA += a[i]
      sumB += b[i]
      sumAA += a[i] * a[i]
      sumAB += a[i] * b[i]
    }
    const den = n * sumAA - sumA * sumA
    if (Math.abs(den) < 1e-6) return null
    m = (n * sumAB - sumA * sumB) / den
    intercept = (sumB - m * sumA) / n
    const errs = []
    for (let i = 0; i < n; i++) errs.push(Math.abs(b[i] - (m * a[i] + intercept)))
    const sorted = errs.slice().sort((x, y) => x - y)
    const thr = Math.max(1, sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * 0.7))])
    const na = []
    const nb = []
    for (let i = 0; i < n; i++) {
      if (errs[i] <= thr) {
        na.push(a[i])
        nb.push(b[i])
      }
    }
    if (na.length < 8) break
    a = na
    b = nb
  }
  // vertical: x - m y - intercept = 0；horizontal: m x - y + intercept = 0
  return vertical ? { a: 1, b: -m, c: -intercept } : { a: m, b: -1, c: intercept }
}

function intersectLines(l1, l2) {
  if (!l1 || !l2) return null
  const d = l1.a * l2.b - l2.a * l1.b
  if (Math.abs(d) < 1e-9) return null
  return {
    x: (l1.b * l2.c - l2.b * l1.c) / d,
    y: (l1.c * l2.a - l2.c * l1.a) / d
  }
}

/** 用填洞后的外轮廓四边交点得到透视四边形；失败则退回 OBB 四角 */
function buildPerspectiveQuad(filled, rect, aw, ah, scale) {
  const grid = new Uint8Array(aw * ah)
  for (let i = 0; i < filled.n; i++) grid[filled.ys[i] * aw + filled.xs[i]] = 1

  const border = []
  for (let i = 0; i < filled.n; i++) {
    const x = filled.xs[i]
    const y = filled.ys[i]
    let isBorder = x === 0 || y === 0 || x === aw - 1 || y === ah - 1
    if (!isBorder) {
      for (let dy = -1; dy <= 1 && !isBorder; dy++) {
        for (let dx = -1; dx <= 1; dx++) {
          if (!grid[(y + dy) * aw + (x + dx)]) {
            isBorder = true
            break
          }
        }
      }
    }
    if (isBorder) border.push({ x, y })
  }
  if (border.length < 40) return null

  const { c, s, meanX, meanY, minU, maxU, minV, maxV } = rect
  const band = Math.max(2, Math.floor(0.04 * Math.min(maxU - minU, maxV - minV)))
  const topPts = []
  const botPts = []
  const leftPts = []
  const rightPts = []
  for (const p of border) {
    const dx = p.x - meanX
    const dy = p.y - meanY
    const u = dx * c + dy * s
    const v = -dx * s + dy * c
    if (v <= minV + band && u > minU + band && u < maxU - band) topPts.push(p)
    if (v >= maxV - band && u > minU + band && u < maxU - band) botPts.push(p)
    if (u <= minU + band && v > minV + band && v < maxV - band) leftPts.push(p)
    if (u >= maxU - band && v > minV + band && v < maxV - band) rightPts.push(p)
  }

  const Lt = fitEdgeLine(topPts, false)
  const Lb = fitEdgeLine(botPts, false)
  const Ll = fitEdgeLine(leftPts, true)
  const Lr = fitEdgeLine(rightPts, true)
  const tl = intersectLines(Lt, Ll)
  const tr = intersectLines(Lt, Lr)
  const br = intersectLines(Lb, Lr)
  const bl = intersectLines(Lb, Ll)
  if (!tl || !tr || !br || !bl) return null

  // 向外扩到齿孔外沿（印刷框内侧需更大余量）
  const src = [tl, tr, br, bl]
  let cx = 0
  let cy = 0
  for (const p of src) {
    cx += p.x
    cy += p.y
  }
  cx /= 4
  cy /= 4
  const expand = 0.11
  return orderQuadStable(
    src.map((p) => ({
      x: (p.x + (p.x - cx) * expand) / scale,
      y: (p.y + (p.y - cy) * expand) / scale
    }))
  )
}

/**
 * 检测印刷框：真闭运算 → 连通域填洞 → 按实心矩形度选框 → 四边交点透视四边形。
 * @returns {{quad: {x:number,y:number}[], angle:number, edgeDeg:number}|null}
 */
export function detectFrameQuad(data, w, h) {
  const maxSide = 560
  const scale = Math.min(1, maxSide / Math.max(w, h))
  const aw = Math.max(32, Math.round(w * scale))
  const ah = Math.max(32, Math.round(h * scale))
  const mask = new Uint8Array(aw * ah)

  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      const [r, g, b] = samplePixel(data, w, h, x / scale, y / scale)
      if (isPrintFrame(r, g, b)) mask[y * aw + x] = 1
    }
  }

  const closed = morphClose(mask, aw, ah, 2)
  const comps = listComponents(closed, aw, ah, 100)
  if (!comps.length) return null

  let best = null
  for (const comp of comps) {
    if (comp.n > aw * ah * 0.85) continue
    const filled = fillComponentHoles(comp, aw, ah)
    if (filled.n < 120) continue

    const step = Math.max(1, Math.ceil(filled.n / 2200))
    const xs = []
    const ys = []
    for (let i = 0; i < filled.n; i += step) {
      xs.push(filled.xs[i])
      ys.push(filled.ys[i])
    }
    const rect = minAreaRectFromPoints(xs, ys, 0.5)
    if (!rect) continue

    const solidity = filled.n / Math.max(1e-6, rect.area)
    if (solidity < 0.55) continue
    const score = solidity * solidity * Math.sqrt(filled.n)
    if (!best || score > best.score) {
      best = { ...rect, score, solidity, xs, ys, filled }
    }
  }
  if (!best) return null

  // 最优角邻域精修到 0.25°
  {
    const { xs, ys, meanX, meanY } = best
    let refined = best
    for (let deg = best.deg - 2; deg <= best.deg + 2; deg += 0.25) {
      const rad = (deg * Math.PI) / 180
      const c = Math.cos(rad)
      const s = Math.sin(rad)
      let minU = Infinity
      let maxU = -Infinity
      let minV = Infinity
      let maxV = -Infinity
      for (let i = 0; i < xs.length; i++) {
        const dx = xs[i] - meanX
        const dy = ys[i] - meanY
        const u = dx * c + dy * s
        const v = -dx * s + dy * c
        if (u < minU) minU = u
        if (u > maxU) maxU = u
        if (v < minV) minV = v
        if (v > maxV) maxV = v
      }
      const bw = maxU - minU
      const bh = maxV - minV
      const area = bw * bh
      if (area < refined.area) {
        refined = { ...refined, deg, minU, maxU, minV, maxV, c, s, bw, bh, area }
      }
    }
    best = refined
  }

  const edgeDeg = best.deg
  let quad = buildPerspectiveQuad(best.filled, best, aw, ah, scale)
  if (!quad) {
    const expand = 0.12
    let { minU, maxU, minV, maxV, c, s, meanX, meanY } = best
    const bwU = maxU - minU
    const bhV = maxV - minV
    minU -= bwU * expand * 0.5
    maxU += bwU * expand * 0.5
    minV -= bhV * expand * 0.5
    maxV += bhV * expand * 0.5
    const cornersLocal = [
      [minU, minV],
      [maxU, minV],
      [maxU, maxV],
      [minU, maxV]
    ]
    quad = orderQuadStable(
      cornersLocal.map(([u, v]) => ({
        x: (meanX + u * c - v * s) / scale,
        y: (meanY + u * s + v * c) / scale
      }))
    )
  }

  // Canvas 顺时针为正；拉平顶边 = -edgeDeg
  let angle = -edgeDeg
  if (Math.abs(angle) > 35) angle = Math.sign(angle) * 35

  return { quad, angle, edgeDeg }
}

/**
 * 兼容旧接口：返回 canvas.rotate 角度（顺时针为正）
 */
export function estimateSkewAngle(data, w, h) {
  const frame = detectFrameQuad(data, w, h)
  if (!frame) return 0
  if (Math.abs(frame.angle) < 0.25) return 0
  return frame.angle
}

function clampSkewAngle(angle) {
  if (!Number.isFinite(angle)) return 0
  if (Math.abs(angle) < 0.25) return 0
  if (Math.abs(angle) > 35) return Math.sign(angle) * 35
  return angle
}

function isQuadAxisAligned(quad, tolDeg = 10) {
  if (!quad || quad.length !== 4) return true
  const edges = [
    [quad[0], quad[1]],
    [quad[1], quad[2]],
    [quad[2], quad[3]],
    [quad[3], quad[0]]
  ]
  for (const [a, b] of edges) {
    const deg = (Math.abs(Math.atan2(b.y - a.y, b.x - a.x)) * 180) / Math.PI
    const neat = Math.min(deg % 90, 90 - (deg % 90))
    if (neat > tolDeg) return false
  }
  return true
}

/** 票面纸张掩膜：含白边齿孔，排除灰卡/黑底/护邮袋外框 */
function buildStampPaperMask(luma, chroma, aw, ah) {
  let darkCount = 0
  for (let i = 0; i < luma.length; i++) if (luma[i] < 60) darkCount++
  const darkFrac = darkCount / luma.length
  const mask = new Uint8Array(luma.length)

  if (darkFrac > 0.12) {
    for (let i = 0; i < luma.length; i++) {
      mask[i] = luma[i] > 72 && luma[i] < 250 ? 1 : 0
    }
    return morphOpenProper(morphClose(mask, aw, ah, 2), aw, ah, 1)
  }

  const art = new Uint8Array(luma.length)
  const paper = new Uint8Array(luma.length)
  const cardboard = new Uint8Array(luma.length)
  for (let i = 0; i < luma.length; i++) {
    art[i] = chroma[i] > 26 ? 1 : 0
    paper[i] = luma[i] > 160 && chroma[i] < 52 ? 1 : 0
    // 仅中灰低彩视为卡纸，避免吃掉票面浅色图稿
    cardboard[i] = luma[i] >= 100 && luma[i] <= 158 && chroma[i] < 32 ? 1 : 0
  }
  let grow = morphClose(art, aw, ah, 3)
  for (let iter = 0; iter < 10; iter++) {
    const dil = morphDilate(grow, aw, ah, 1)
    const next = new Uint8Array(grow.length)
    for (let i = 0; i < next.length; i++) {
      next[i] = dil[i] && !cardboard[i] && (grow[i] || paper[i] || art[i]) ? 1 : 0
    }
    grow = next
  }
  return morphClose(grow, aw, ah, 2)
}

function pickBestStampComponent(comps, aw, ah) {
  if (!comps?.length) return null
  const area = aw * ah
  const cx0 = aw * 0.5
  const cy0 = ah * 0.5
  let best = null
  for (const comp of comps) {
    const filled = fillComponentHoles(comp, aw, ah)
    if (filled.n < 80) continue
    const cover = filled.n / area
    if (cover < 0.08 || cover > 0.96) continue
    let minX = Infinity
    let minY = Infinity
    let maxX = -Infinity
    let maxY = -Infinity
    let sx = 0
    let sy = 0
    for (let i = 0; i < filled.n; i++) {
      const x = filled.xs[i]
      const y = filled.ys[i]
      sx += x
      sy += y
      if (x < minX) minX = x
      if (y < minY) minY = y
      if (x > maxX) maxX = x
      if (y > maxY) maxY = y
    }
    const bw = maxX - minX + 1
    const bh = maxY - minY + 1
    const aspect = Math.max(bw, bh) / Math.max(1e-6, Math.min(bw, bh))
    if (aspect > 2.4 || aspect < 0.45) continue
    const mx = sx / filled.n
    const my = sy / filled.n
    const dist = Math.hypot(mx - cx0, my - cy0) / Math.hypot(aw, ah)
    const score = filled.n * (1.15 - dist) * (aspect < 1.85 ? 1 : 0.85)
    if (!best || score > best.score) {
      best = { filled, minX, minY, maxX, maxY, bw, bh, score, cover }
    }
  }
  return best
}

function analyzeStampPaper(data, w, h, maxSide = 720) {
  const scale = Math.min(1, maxSide / Math.max(w, h))
  const aw = Math.max(32, Math.round(w * scale))
  const ah = Math.max(32, Math.round(h * scale))
  const luma = new Float32Array(aw * ah)
  const chroma = new Float32Array(aw * ah)
  let darkCount = 0
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      const [r, g, b] = samplePixel(data, w, h, x / scale, y / scale)
      const i = y * aw + x
      luma[i] = 0.299 * r + 0.587 * g + 0.114 * b
      chroma[i] = Math.max(r, g, b) - Math.min(r, g, b)
      if (luma[i] < 60) darkCount++
    }
  }
  const mask = buildStampPaperMask(luma, chroma, aw, ah)
  const comps = listComponents(mask, aw, ah, 100)
  const best = pickBestStampComponent(comps, aw, ah)
  let edgeDeg = 0
  let canvasAngle = 0
  if (best) {
    const step = Math.max(1, Math.ceil(best.filled.n / 2000))
    const xs = []
    const ys = []
    for (let i = 0; i < best.filled.n; i += step) {
      xs.push(best.filled.xs[i])
      ys.push(best.filled.ys[i])
    }
    const rect = minAreaRectFromPoints(xs, ys, 0.25)
    if (rect) {
      edgeDeg = rect.deg
      canvasAngle = clampSkewAngle(-edgeDeg)
    }
  }
  return {
    scale,
    aw,
    ah,
    darkFrac: darkCount / (aw * ah),
    best,
    edgeDeg,
    canvasAngle
  }
}

/** 扶正后按齿孔外沿收紧 AABB（略留齿尖） */
function tightStampAabb(data, w, h) {
  const analyzed = analyzeStampPaper(data, w, h)
  const { best, scale } = analyzed
  if (!best) return null
  const pad = Math.max(3, Math.round(Math.max(best.bw, best.bh) * 0.018))
  const x0 = Math.max(0, Math.floor(best.minX / scale) - pad)
  const y0 = Math.max(0, Math.floor(best.minY / scale) - pad)
  const x1 = Math.min(w, Math.ceil((best.maxX + 1) / scale) + pad)
  const y1 = Math.min(h, Math.ceil((best.maxY + 1) / scale) + pad)
  return { x: x0, y: y0, w: Math.max(8, x1 - x0), h: Math.max(8, y1 - y0) }
}

/**
 * 二次精修：估倾角扶正 → 贴齿孔 AABB。
 * hintAngle 为 canvas 顺时针角（与 rotateCanvas 一致）。
 */
function refineTightStamp(canvas, hintAngle = 0) {
  if (!canvas) return { canvas: null, angle: 0 }
  const w = canvas.width
  const h = canvas.height
  const ctx = canvas.getContext('2d', { willReadFrequently: true })
  const { data } = ctx.getImageData(0, 0, w, h)

  const paper = analyzeStampPaper(data, w, h)
  let angle = 0
  // 深色底优先纸面 OBB；彩色票优先印刷框，再回退纸面
  if (paper.darkFrac > 0.12) {
    angle = paper.canvasAngle
  }
  if (Math.abs(angle) < 0.25) {
    const frame = detectFrameQuad(data, w, h)
    if (frame) angle = clampSkewAngle(frame.angle)
  }
  if (Math.abs(angle) < 0.25) angle = paper.canvasAngle
  if (Math.abs(angle) < 0.25) angle = clampSkewAngle(hintAngle)

  const work = Math.abs(angle) >= 0.25 ? rotateCanvas(canvas, angle) : canvas
  const wctx = work.getContext('2d', { willReadFrequently: true })
  const img = wctx.getImageData(0, 0, work.width, work.height)
  let rect = tightStampAabb(img.data, work.width, work.height)
  if (!rect) {
    return { canvas: work === canvas ? cropCanvas(canvas, 0, 0, w, h) : work, angle }
  }
  let out = cropCanvas(work, rect.x, rect.y, rect.w, rect.h)

  // 微倾角再修：印刷框 + 纸面 OBB 取较大者
  const octx = out.getContext('2d', { willReadFrequently: true })
  const od = octx.getImageData(0, 0, out.width, out.height)
  const frame2 = detectFrameQuad(od.data, out.width, out.height)
  const paper2 = analyzeStampPaper(od.data, out.width, out.height)
  let a2 = frame2 ? clampSkewAngle(frame2.angle) : 0
  if (Math.abs(paper2.canvasAngle) > Math.abs(a2)) a2 = paper2.canvasAngle
  if (Math.abs(a2) >= 0.3) {
    const work2 = rotateCanvas(out, a2)
    const w2ctx = work2.getContext('2d', { willReadFrequently: true })
    const img2 = w2ctx.getImageData(0, 0, work2.width, work2.height)
    const rect2 = tightStampAabb(img2.data, work2.width, work2.height)
    if (rect2) out = cropCanvas(work2, rect2.x, rect2.y, rect2.w, rect2.h)
    else out = work2
    angle += a2
  }
  return { canvas: out, angle }
}

/** 求 3x3 单应矩阵（src→dst），返回 row-major 9 元 */
function getPerspectiveTransform(src, dst) {
  // 解 8 元线性方程
  const A = []
  const b = []
  for (let i = 0; i < 4; i++) {
    const x = src[i].x
    const y = src[i].y
    const u = dst[i].x
    const v = dst[i].y
    A.push([x, y, 1, 0, 0, 0, -u * x, -u * y])
    b.push(u)
    A.push([0, 0, 0, x, y, 1, -v * x, -v * y])
    b.push(v)
  }
  const h8 = solveLinear8(A, b)
  if (!h8) return null
  return [h8[0], h8[1], h8[2], h8[3], h8[4], h8[5], h8[6], h8[7], 1]
}

function solveLinear8(A, b) {
  // 高斯消元
  const n = 8
  const M = A.map((row, i) => row.concat([b[i]]))
  for (let col = 0; col < n; col++) {
    let pivot = col
    for (let r = col + 1; r < n; r++) {
      if (Math.abs(M[r][col]) > Math.abs(M[pivot][col])) pivot = r
    }
    if (Math.abs(M[pivot][col]) < 1e-10) return null
    if (pivot !== col) {
      const tmp = M[col]
      M[col] = M[pivot]
      M[pivot] = tmp
    }
    const div = M[col][col]
    for (let c = col; c <= n; c++) M[col][c] /= div
    for (let r = 0; r < n; r++) {
      if (r === col) continue
      const f = M[r][col]
      for (let c = col; c <= n; c++) M[r][c] -= f * M[col][c]
    }
  }
  return M.map((row) => row[n])
}

function invertHomography(H) {
  // 3x3 invert
  const [a, b, c, d, e, f, g, h, i] = H
  const A = e * i - f * h
  const B = c * h - b * i
  const C = b * f - c * e
  const D = f * g - d * i
  const E = a * i - c * g
  const F = c * d - a * f
  const G = d * h - e * g
  const Hh = b * g - a * h
  const I = a * e - b * d
  const det = a * A + b * D + c * G
  if (Math.abs(det) < 1e-12) return null
  const invDet = 1 / det
  return [A, B, C, D, E, F, G, Hh, I].map((v) => v * invDet)
}

function applyHomography(H, x, y) {
  const u = H[0] * x + H[1] * y + H[2]
  const v = H[3] * x + H[4] * y + H[5]
  const w = H[6] * x + H[7] * y + H[8]
  return { x: u / w, y: v / w }
}

function sampleBilinear(data, w, h, x, y) {
  if (x < 0 || y < 0 || x >= w - 1 || y >= h - 1) return [236, 232, 224]
  const x0 = Math.floor(x)
  const y0 = Math.floor(y)
  const dx = x - x0
  const dy = y - y0
  const i00 = (y0 * w + x0) * 4
  const i10 = i00 + 4
  const i01 = i00 + w * 4
  const i11 = i01 + 4
  const out = [0, 0, 0]
  for (let k = 0; k < 3; k++) {
    const v00 = data[i00 + k]
    const v10 = data[i10 + k]
    const v01 = data[i01 + k]
    const v11 = data[i11 + k]
    out[k] = Math.round(
      v00 * (1 - dx) * (1 - dy) + v10 * dx * (1 - dy) + v01 * (1 - dx) * dy + v11 * dx * dy
    )
  }
  return out
}

/**
 * 把印刷框四角透视拉正为轴对齐矩形
 * @returns {{canvas: HTMLCanvasElement, angle: number}|null}
 */
export function warpStampByQuad(sourceCanvas, quad) {
  if (!quad || quad.length !== 4) return null
  const dist = (a, b) => Math.hypot(a.x - b.x, a.y - b.y)
  const width = Math.max(dist(quad[0], quad[1]), dist(quad[3], quad[2]))
  const height = Math.max(dist(quad[0], quad[3]), dist(quad[1], quad[2]))
  const outW = Math.max(32, Math.round(width))
  const outH = Math.max(32, Math.round(height))
  const dst = [
    { x: 0, y: 0 },
    { x: outW - 1, y: 0 },
    { x: outW - 1, y: outH - 1 },
    { x: 0, y: outH - 1 }
  ]
  const H = getPerspectiveTransform(quad, dst)
  if (!H) return null
  const Hinv = invertHomography(H)
  if (!Hinv) return null

  const w = sourceCanvas.width
  const h = sourceCanvas.height
  const ctx = sourceCanvas.getContext('2d', { willReadFrequently: true })
  const { data } = ctx.getImageData(0, 0, w, h)
  const out = document.createElement('canvas')
  out.width = outW
  out.height = outH
  const octx = out.getContext('2d')
  const img = octx.createImageData(outW, outH)
  for (let y = 0; y < outH; y++) {
    for (let x = 0; x < outW; x++) {
      const p = applyHomography(Hinv, x, y)
      const [r, g, b] = sampleBilinear(data, w, h, p.x, p.y)
      const i = (y * outW + x) * 4
      img.data[i] = r
      img.data[i + 1] = g
      img.data[i + 2] = b
      img.data[i + 3] = 255
    }
  }
  octx.putImageData(img, 0, 0)

  const top = [quad[0], quad[1]].sort((a, b) => a.x - b.x)
  const edgeDeg = (Math.atan2(top[1].y - top[0].y, top[1].x - top[0].x) * 180) / Math.PI
  return { canvas: out, angle: -edgeDeg }
}

/** 在检测框附近按主体像素收紧/微扩包围盒 */
function tightenRectByBody(data, w, h, rect) {
  const pad = Math.round(Math.max(rect.w, rect.h) * 0.08)
  const x0 = Math.max(0, rect.x - pad)
  const y0 = Math.max(0, rect.y - pad)
  const x1 = Math.min(w, rect.x + rect.w + pad)
  const y1 = Math.min(h, rect.y + rect.h + pad)

  let minX = x1
  let minY = y1
  let maxX = x0
  let maxY = y0
  let count = 0
  const step = Math.max(1, Math.floor(Math.min(x1 - x0, y1 - y0) / 220))

  for (let y = y0; y < y1; y += step) {
    for (let x = x0; x < x1; x += step) {
      const i = (y * w + x) * 4
      if (!isStampBody(data[i], data[i + 1], data[i + 2])) continue
      if (x < minX) minX = x
      if (y < minY) minY = y
      if (x > maxX) maxX = x
      if (y > maxY) maxY = y
      count++
    }
  }

  if (count < 40) return rect

  const m = Math.max(4, Math.round(Math.max(maxX - minX, maxY - minY) * 0.03))
  const nx0 = Math.max(0, minX - m)
  const ny0 = Math.max(0, minY - m)
  const nx1 = Math.min(w, maxX + m + 1)
  const ny1 = Math.min(h, maxY + m + 1)
  return {
    x: nx0,
    y: ny0,
    w: Math.max(8, nx1 - nx0),
    h: Math.max(8, ny1 - ny0)
  }
}

function rotateCanvas(source, angleDeg, fill = '#ece8e0') {
  if (!angleDeg) {
    const copy = document.createElement('canvas')
    copy.width = source.width
    copy.height = source.height
    copy.getContext('2d').drawImage(source, 0, 0)
    return copy
  }
  const rad = (angleDeg * Math.PI) / 180
  const w = source.width
  const h = source.height
  const cos = Math.abs(Math.cos(rad))
  const sin = Math.abs(Math.sin(rad))
  const nw = Math.ceil(w * cos + h * sin)
  const nh = Math.ceil(w * sin + h * cos)
  const out = document.createElement('canvas')
  out.width = nw
  out.height = nh
  const ctx = out.getContext('2d')
  ctx.fillStyle = fill
  ctx.fillRect(0, 0, nw, nh)
  ctx.translate(nw / 2, nh / 2)
  ctx.rotate(rad)
  ctx.drawImage(source, -w / 2, -h / 2)
  return out
}

/** 将点按与 rotateCanvas 相同的约定映射到旋转后画布 */
function mapPointAfterRotate(x, y, srcW, srcH, dstW, dstH, angleDeg) {
  const rad = (angleDeg * Math.PI) / 180
  const cos = Math.cos(rad)
  const sin = Math.sin(rad)
  const dx = x - srcW / 2
  const dy = y - srcH / 2
  // canvas 正角为顺时针
  return {
    x: dstW / 2 + dx * cos + dy * sin,
    y: dstH / 2 - dx * sin + dy * cos
  }
}

function cropCanvas(source, x, y, cw, ch) {
  const out = document.createElement('canvas')
  out.width = Math.max(8, Math.round(cw))
  out.height = Math.max(8, Math.round(ch))
  out
    .getContext('2d')
    .drawImage(source, x, y, out.width, out.height, 0, 0, out.width, out.height)
  return out
}

function morphDilate(mask, aw, ah, radius = 2) {
  const out = new Uint8Array(mask.length)
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      let v = 0
      for (let dy = -radius; dy <= radius && !v; dy++) {
        for (let dx = -radius; dx <= radius; dx++) {
          const nx = x + dx
          const ny = y + dy
          if (nx < 0 || ny < 0 || nx >= aw || ny >= ah) continue
          if (mask[ny * aw + nx]) {
            v = 1
            break
          }
        }
      }
      out[y * aw + x] = v
    }
  }
  return out
}

function morphOpenProper(mask, aw, ah, radius = 2) {
  const er = new Uint8Array(mask.length)
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      let ok = 1
      for (let dy = -radius; dy <= radius && ok; dy++) {
        for (let dx = -radius; dx <= radius; dx++) {
          const nx = x + dx
          const ny = y + dy
          if (nx < 0 || ny < 0 || nx >= aw || ny >= ah || !mask[ny * aw + nx]) {
            ok = 0
            break
          }
        }
      }
      er[y * aw + x] = ok
    }
  }
  return morphDilate(er, aw, ah, radius)
}

function rectFromObb(rect, scale, expand = 0.08) {
  let { minU, maxU, minV, maxV, c, s, meanX, meanY, deg } = rect
  const bwU = maxU - minU
  const bhV = maxV - minV
  minU -= bwU * expand * 0.5
  maxU += bwU * expand * 0.5
  minV -= bhV * expand * 0.5
  maxV += bhV * expand * 0.5
  const corners = [
    [minU, minV],
    [maxU, minV],
    [maxU, maxV],
    [minU, maxV]
  ].map(([u, v]) => ({
    x: (meanX + u * c - v * s) / scale,
    y: (meanY + u * s + v * c) / scale
  }))
  const edgeDeg = deg
  let angle = -edgeDeg
  if (Math.abs(angle) > 35) angle = Math.sign(angle) * 35
  return { quad: orderQuadStable(corners), angle, edgeDeg }
}

function stampLikeFilter(cands, aw, ah, opts = {}) {
  const coverLo = opts.coverLo ?? 0.015
  const coverHi = opts.coverHi ?? 0.28
  const aspectLo = opts.aspectLo ?? 0.55
  const aspectHi = opts.aspectHi ?? 3.6
  const solLo = opts.solLo ?? 0.5
  const area = aw * ah
  let list = cands.filter((c) => {
    const cover = c.filledN / area
    const aspect = Math.max(c.bw, c.bh) / Math.max(1e-6, Math.min(c.bw, c.bh))
    return cover >= coverLo && cover <= coverHi && aspect >= aspectLo && aspect <= aspectHi && c.solidity >= solLo
  })
  if (list.length < 2) return list
  list.sort((a, b) => b.filledN - a.filledN)
  const median = list[Math.floor(list.length / 2)].filledN
  list = list.filter((c) => c.filledN >= median * 0.45 && c.filledN <= median * 2.2)
  // 阅读顺序：先上后下、先左后右
  list.sort((a, b) => {
    const dy = a.meanY - b.meanY
    if (Math.abs(dy) > Math.min(a.bh, b.bh) * 0.35) return dy
    return a.meanX - b.meanX
  })
  return list
}

function componentsToObbCands(comps, aw, ah) {
  const out = []
  for (const comp of comps) {
    const filled = fillComponentHoles(comp, aw, ah)
    if (filled.n < 80) continue
    const step = Math.max(1, Math.ceil(filled.n / 1800))
    const xs = []
    const ys = []
    for (let i = 0; i < filled.n; i += step) {
      xs.push(filled.xs[i])
      ys.push(filled.ys[i])
    }
    const rect = minAreaRectFromPoints(xs, ys, 0.5)
    if (!rect) continue
    const solidity = filled.n / Math.max(1e-6, rect.area)
    out.push({ ...rect, solidity, filledN: filled.n, filled })
  }
  return out
}

/**
 * 黑底单枚：用亮色票纸岛估四角（避免 detectFrameQuad 锁到彩色图稿竖条）
 * @returns {{quad, angle, edgeDeg}|null}
 */
export function detectDarkPaperQuad(data, w, h) {
  const analyzed = analyzeStampPaper(data, w, h, 900)
  if (analyzed.darkFrac < 0.12 || !analyzed.best) return null
  const { best, scale, aw, ah } = analyzed
  const cover = best.filled.n / (aw * ah)
  if (cover < 0.06 || cover > 0.96) return null
  const aspect = Math.max(best.bw, best.bh) / Math.max(1e-6, Math.min(best.bw, best.bh))
  if (aspect > 3.8 || aspect < 0.4) return null

  const step = Math.max(1, Math.ceil(best.filled.n / 2200))
  const xs = []
  const ys = []
  for (let i = 0; i < best.filled.n; i += step) {
    xs.push(best.filled.xs[i])
    ys.push(best.filled.ys[i])
  }
  const rect = minAreaRectFromPoints(xs, ys, 0.25)
  if (!rect) {
    // 退回 AABB
    const pad = Math.max(2, Math.round(Math.max(best.bw, best.bh) * 0.012))
    return {
      quad: orderQuadStable([
        { x: (best.minX - pad) / scale, y: (best.minY - pad) / scale },
        { x: (best.maxX + 1 + pad) / scale, y: (best.minY - pad) / scale },
        { x: (best.maxX + 1 + pad) / scale, y: (best.maxY + 1 + pad) / scale },
        { x: (best.minX - pad) / scale, y: (best.maxY + 1 + pad) / scale }
      ]),
      angle: analyzed.canvasAngle || 0,
      edgeDeg: analyzed.edgeDeg || 0
    }
  }
  return rectFromObb({ ...rect, filledN: best.filled.n }, scale, 0.015)
}

/**
 * 多枚票面区域检测：
 * - 深色底扫描件：亮岛分割（含单枚）
 * - 浅底/护邮袋：彩色图稿斑块 + 有限扩到白边
 * @returns {{quad, angle, edgeDeg}[]}
 */
export function detectStampRegions(data, w, h) {
  // 护邮袋散票在 960 边长上更稳，避免两枚粘连或漏检
  const maxSide = 960
  const scale = Math.min(1, maxSide / Math.max(w, h))
  const aw = Math.max(32, Math.round(w * scale))
  const ah = Math.max(32, Math.round(h * scale))
  const luma = new Float32Array(aw * ah)
  const chroma = new Float32Array(aw * ah)
  let darkCount = 0
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      const [r, g, b] = samplePixel(data, w, h, x / scale, y / scale)
      const idx = y * aw + x
      const yy = 0.299 * r + 0.587 * g + 0.114 * b
      const ch = Math.max(r, g, b) - Math.min(r, g, b)
      luma[idx] = yy
      chroma[idx] = ch
      if (yy < 55) darkCount++
    }
  }
  const darkFrac = darkCount / (aw * ah)

  // A) 深色底：亮色票面岛（单枚/多枚都走这里，禁止落到彩色图稿竖条）
  if (darkFrac > 0.18) {
    const paper = new Uint8Array(aw * ah)
    for (let i = 0; i < paper.length; i++) paper[i] = luma[i] > 55 && luma[i] < 250 ? 1 : 0
    let mask = morphClose(paper, aw, ah, 2)
    mask = morphOpenProper(mask, aw, ah, 2)
    const comps = listComponents(mask, aw, ah, 120)
    const cands = componentsToObbCands(comps, aw, ah)
    // 多枚时单枚占比小；特写单枚可到 0.85
    let picked = stampLikeFilter(cands, aw, ah, {
      coverLo: 0.02,
      coverHi: 0.88,
      solLo: 0.58,
      aspectLo: 0.4,
      aspectHi: 3.8
    })
    if (picked.length >= 2) {
      return picked.map((c) => rectFromObb(c, scale, 0.02))
    }
    if (picked.length === 1) {
      return [rectFromObb(picked[0], scale, 0.015)]
    }
    // 过滤过严时取最大亮岛
    const loose = cands
      .filter((c) => {
        const cover = c.filledN / (aw * ah)
        const aspect = Math.max(c.bw, c.bh) / Math.max(1e-6, Math.min(c.bw, c.bh))
        return cover >= 0.05 && cover <= 0.95 && c.solidity >= 0.5 && aspect <= 4.0
      })
      .sort((a, b) => b.filledN - a.filledN)
    if (loose.length) {
      return [rectFromObb(loose[0], scale, 0.015)]
    }
  }

  // B) 彩色图稿斑块（灰底护邮袋、散票）——黑底已在 A 处理，避免锁到人物剪影
  if (darkFrac <= 0.18) {
    const art = new Uint8Array(aw * ah)
    for (let i = 0; i < art.length; i++) art[i] = chroma[i] > 30 ? 1 : 0
    let mask = morphClose(art, aw, ah, 4)
    mask = morphOpenProper(mask, aw, ah, 2)
    // 有限扩进白边（分枚略宽，贴齿孔交给 refine）
    const paper = new Uint8Array(aw * ah)
    for (let i = 0; i < paper.length; i++) {
      paper[i] = luma[i] > 150 && chroma[i] < 40 ? 1 : 0
    }
    let grow = mask
    for (let iter = 0; iter < 14; iter++) {
      const dil = morphDilate(grow, aw, ah, 1)
      const next = new Uint8Array(grow.length)
      for (let i = 0; i < next.length; i++) {
        next[i] = dil[i] && (grow[i] || paper[i]) ? 1 : 0
      }
      grow = next
    }
    const comps = listComponents(grow, aw, ah, 120)
    const cands = componentsToObbCands(comps, aw, ah)
    const picked = stampLikeFilter(cands, aw, ah, {
      coverLo: 0.015,
      coverHi: 0.28,
      solLo: 0.55,
      aspectLo: 0.45,
      aspectHi: 3.5
    })
    if (picked.length >= 2) {
      return picked.map((c) => rectFromObb(c, scale, 0.03))
    }
  }

  // C) 单枚护邮袋：去掉贴边连通的亮区，取最大岛（仅浅底）
  if (darkFrac <= 0.18) {
    const mid = new Uint8Array(aw * ah)
    for (let i = 0; i < mid.length; i++) {
      mid[i] = luma[i] > 110 && luma[i] < 220 ? 1 : 0
    }
    let mask = morphClose(mid, aw, ah, 3)
    mask = morphOpenProper(mask, aw, ah, 2)
    // 清除与图像边界连通的区域（外框/眩光）
    const reach = new Uint8Array(mask.length)
    const qx = new Int32Array(mask.length)
    const qy = new Int32Array(mask.length)
    let head = 0
    let tail = 0
    const push = (x, y) => {
      const i = y * aw + x
      if (!mask[i] || reach[i]) return
      reach[i] = 1
      qx[tail] = x
      qy[tail] = y
      tail++
    }
    for (let x = 0; x < aw; x++) {
      push(x, 0)
      push(x, ah - 1)
    }
    for (let y = 0; y < ah; y++) {
      push(0, y)
      push(aw - 1, y)
    }
    while (head < tail) {
      const cx = qx[head]
      const cy = qy[head]
      head++
      for (const [dx, dy] of [
        [-1, 0],
        [1, 0],
        [0, -1],
        [0, 1]
      ]) {
        const nx = cx + dx
        const ny = cy + dy
        if (nx < 0 || ny < 0 || nx >= aw || ny >= ah) continue
        push(nx, ny)
      }
    }
    const island = new Uint8Array(mask.length)
    for (let i = 0; i < island.length; i++) {
      if (mask[i] && !reach[i]) island[i] = 1
    }
    const comps = listComponents(island, aw, ah, 200)
    const cands = componentsToObbCands(comps, aw, ah)
      .filter((c) => {
        const cover = c.filledN / (aw * ah)
        const aspect = Math.max(c.bw, c.bh) / Math.max(1e-6, Math.min(c.bw, c.bh))
        return cover >= 0.08 && cover <= 0.75 && c.solidity >= 0.55 && aspect <= 2.2
      })
      .sort((a, b) => b.filledN - a.filledN)
    if (cands.length) {
      return [rectFromObb(cands[0], scale, 0.03)]
    }
  }

  return []
}

/**
 * 黑底/灰底单票抠图：近背景硬透明，齿孔谷按亮度切开，内部图稿孔填回。
 * 灰桌面横拍时不能把 bg 阈值封死在 42，否则整片灰底会被当成票纸留下。
 * @returns {{ canvas: HTMLCanvasElement, hasTransparent: boolean }}
 */
function cutoutStampOnBlack(sourceCanvas) {
  if (!sourceCanvas) return { canvas: sourceCanvas, hasTransparent: false }
  const w = sourceCanvas.width
  const h = sourceCanvas.height
  if (w < 8 || h < 8) return { canvas: sourceCanvas, hasTransparent: false }

  const ctx = sourceCanvas.getContext('2d', { willReadFrequently: true })
  const img = ctx.getImageData(0, 0, w, h)
  const data = img.data
  const luma = new Float32Array(w * h)
  const border = []
  let borderChromaSum = 0
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = (y * w + x) * 4
      const yv = 0.299 * data[i] + 0.587 * data[i + 1] + 0.114 * data[i + 2]
      luma[y * w + x] = yv
      if (y === 0 || y === h - 1 || x === 0 || x === w - 1) {
        border.push(yv)
        borderChromaSum +=
          Math.max(data[i], data[i + 1], data[i + 2]) - Math.min(data[i], data[i + 1], data[i + 2])
      }
    }
  }
  border.sort((a, b) => a - b)
  const borderP35 = border[Math.floor(border.length * 0.35)] || 0
  const borderMed = border[Math.floor(border.length * 0.5)] || 0
  const borderChroma = border.length ? borderChromaSum / border.length : 0
  // 灰桌面/浅底：外圈中亮低彩；真黑底：外圈很暗
  const grayBg = borderMed > 58 && borderMed < 210 && borderChroma < 28
  const bgL = grayBg ? borderP35 : Math.min(42, borderP35)
  // 灰底时种子只要明显亮于桌面的票纸；黑底保持原阈值
  const hard = grayBg ? Math.max(borderMed + 18, bgL + 22, 118) : Math.max(bgL + 22, 48)
  const full = Math.max(hard + 38, 100)

  // 二值前景：轻度开运算去噪，只取最大主票（避免强开切断毛发/文字）
  const mask = new Uint8Array(w * h)
  for (let i = 0; i < luma.length; i++) mask[i] = luma[i] > hard ? 1 : 0
  const opened = morphOpenProper(mask, w, h, 1)
  const comps = listComponents(opened, w, h, 80)
  const best = pickBestStampComponent(comps, w, h)
  if (!best) return { canvas: sourceCanvas, hasTransparent: false }

  const filled = fillComponentHoles(best.filled, w, h)
  const bin = new Uint8Array(w * h)
  for (let i = 0; i < filled.n; i++) bin[filled.ys[i] * w + filled.xs[i]] = 1

  // 先把暗色图稿并进主票（从亮票纸膨胀），再按「齿深」内缩做保护区
  const artFloor = bgL + 12
  let body = bin.slice()
  for (let iter = 0; iter < 14; iter++) {
    const dil = morphDilate(body, w, h, 1)
    let changed = false
    for (let i = 0; i < body.length; i++) {
      if (!dil[i] || body[i]) continue
      if (luma[i] > artFloor && luma[i] < 252) {
        body[i] = 1
        changed = true
      }
    }
    if (!changed) break
  }
  // 内容保护区：按边长估计平均齿深内缩（与服务端凸包齿深同思路）
  const inset = Math.max(2, Math.min(10, Math.round(0.016 * Math.min(w, h))))
  let core = body
  const erodeSteps = Math.max(1, Math.ceil(inset / 2))
  for (let s = 0; s < erodeSteps; s++) core = morphErode(core, w, h, 2)
  // 保护区外只清拍摄黑底；票纸/彩墨/暗毛保留；外圈再松一点清黑边
  const bgThr = Math.min(Math.max(bgL + 22, 44), hard + 6)
  const bgThrLoose = Math.min(Math.max(bgL + 34, 56), hard + 18)

  const alpha = new Uint8Array(w * h)
  for (let i = 0; i < luma.length; i++) {
    const yv = luma[i]
    const px = i * 4
    const chroma = Math.max(data[px], data[px + 1], data[px + 2]) - Math.min(data[px], data[px + 1], data[px + 2])
    const isContent = (yv > hard && yv < 252) || chroma >= 18 || (yv > bgL + 10 && chroma >= 12)
    const isPhotoBg = yv <= bgThr && chroma < 22
    if (core[i]) alpha[i] = 255
    else if (body[i] && !(isPhotoBg && !isContent)) alpha[i] = 255
  }

  // 从外向内剥离齿孔外黑边（多趟，阈值略松以清掉抬亮黑晕）
  for (let pass = 0; pass < 10; pass++) {
    const next = alpha.slice()
    let changed = false
    const thr = Math.min(bgThrLoose + pass * 2, Math.max(hard + 28, 92))
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x
        if (!alpha[i] || core[i]) continue
        const px = i * 4
        const yv = luma[i]
        const chroma =
          Math.max(data[px], data[px + 1], data[px + 2]) -
          Math.min(data[px], data[px + 1], data[px + 2])
        // 亮票纸/彩墨才算内容；中灰晕边不算
        const isContent =
          (yv >= Math.max(hard + 28, 110) && yv < 252) ||
          chroma >= 20 ||
          (yv > bgL + 16 && chroma >= 14)
        if (isContent) continue
        if (!(yv <= thr && chroma < 30)) continue
        let touchOut = false
        for (let dy = -2; dy <= 2 && !touchOut; dy++) {
          for (let dx = -2; dx <= 2; dx++) {
            const nx = x + dx
            const ny = y + dy
            if (nx < 0 || ny < 0 || nx >= w || ny >= h || !alpha[ny * w + nx]) {
              touchOut = true
              break
            }
          }
        }
        if (!touchOut) continue
        next[i] = 0
        changed = true
      }
    }
    for (let i = 0; i < alpha.length; i++) alpha[i] = next[i]
    if (!changed) break
  }

  // 最外圈：只抠非图稿的黑底/中灰晕边，齿孔内侧彩墨保留
  {
    const brightPaper = Math.max(hard + 40, 125)
    const next = alpha.slice()
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x
        if (!alpha[i] || core[i]) continue
        const px = i * 4
        const yv = luma[i]
        const chroma =
          Math.max(data[px], data[px + 1], data[px + 2]) -
          Math.min(data[px], data[px + 1], data[px + 2])
        const isContent =
          (yv >= brightPaper && yv < 252) || chroma >= 18 || (yv > bgL + 14 && chroma >= 14)
        if (isContent) continue
        const aaGray = yv >= Math.max(hard - 12, 30) && yv < brightPaper && chroma < 18
        const photoBg = yv <= Math.max(bgThrLoose + 8, 72) && chroma < 22
        let touchOut = false
        for (let dy = -1; dy <= 1 && !touchOut; dy++) {
          for (let dx = -1; dx <= 1; dx++) {
            const nx = x + dx
            const ny = y + dy
            if (nx < 0 || ny < 0 || nx >= w || ny >= h || !alpha[ny * w + nx]) {
              touchOut = true
              break
            }
          }
        }
        if (touchOut && (aaGray || photoBg)) next[i] = 0
      }
    }
    for (let i = 0; i < alpha.length; i++) alpha[i] = next[i]
  }

  // 再清一圈贴边近黑/中灰（压缩后常见抬亮黑边）
  {
    const next = alpha.slice()
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x
        if (!alpha[i] || core[i]) continue
        const px = i * 4
        const yv = luma[i]
        const chroma =
          Math.max(data[px], data[px + 1], data[px + 2]) -
          Math.min(data[px], data[px + 1], data[px + 2])
        if (chroma >= 16) continue
        if (yv >= Math.max(hard + 36, 120)) continue
        let touchOut = false
        for (let dy = -1; dy <= 1 && !touchOut; dy++) {
          for (let dx = -1; dx <= 1; dx++) {
            const nx = x + dx
            const ny = y + dy
            if (nx < 0 || ny < 0 || nx >= w || ny >= h || !alpha[ny * w + nx]) {
              touchOut = true
              break
            }
          }
        }
        if (touchOut) next[i] = 0
      }
    }
    for (let i = 0; i < alpha.length; i++) alpha[i] = next[i]
  }

  const out = document.createElement('canvas')
  out.width = w
  out.height = h
  const octx = out.getContext('2d')
  const outImg = octx.createImageData(w, h)
  const od = outImg.data

  for (let i = 0; i < luma.length; i++) {
    const px = i * 4
    if (!alpha[i]) {
      od[px] = od[px + 1] = od[px + 2] = od[px + 3] = 0
      continue
    }
    od[px] = data[px]
    od[px + 1] = data[px + 1]
    od[px + 2] = data[px + 2]
    od[px + 3] = 255
  }
  octx.putImageData(outImg, 0, 0)

  // 按 alpha 收紧包围盒
  let minX = w
  let minY = h
  let maxX = 0
  let maxY = 0
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (od[(y * w + x) * 4 + 3] < 8) continue
      if (x < minX) minX = x
      if (y < minY) minY = y
      if (x > maxX) maxX = x
      if (y > maxY) maxY = y
    }
  }
  if (maxX <= minX || maxY <= minY) return { canvas: out, hasTransparent: true }
  const x0 = Math.max(0, minX)
  const y0 = Math.max(0, minY)
  const tw = Math.min(w, maxX + 1) - x0
  const th = Math.min(h, maxY + 1) - y0
  const trimmed = document.createElement('canvas')
  trimmed.width = tw
  trimmed.height = th
  trimmed.getContext('2d').drawImage(out, x0, y0, tw, th, 0, 0, tw, th)
  return { canvas: trimmed, hasTransparent: true }
}

function morphErode(mask, aw, ah, radius = 2) {
  const out = new Uint8Array(mask.length)
  const r = Math.max(1, radius | 0)
  for (let y = 0; y < ah; y++) {
    for (let x = 0; x < aw; x++) {
      let ok = 1
      for (let dy = -r; dy <= r && ok; dy++) {
        for (let dx = -r; dx <= r; dx++) {
          const nx = x + dx
          const ny = y + dy
          if (nx < 0 || ny < 0 || nx >= aw || ny >= ah || !mask[ny * aw + nx]) {
            ok = 0
            break
          }
        }
      }
      out[y * aw + x] = ok
    }
  }
  return out
}

/** 入库统一长边像素，避免远近拍摄导致文件分辨率差太多 */
export function normalizeStampCanvasSize(canvas, longEdge = 1600) {
  if (!canvas) return canvas
  const w = canvas.width
  const h = canvas.height
  const long = Math.max(w, h)
  if (long < 24) return canvas
  const scale = longEdge / long
  if (Math.abs(scale - 1) < 0.06) return canvas
  const out = document.createElement('canvas')
  out.width = Math.max(8, Math.round(w * scale))
  out.height = Math.max(8, Math.round(h * scale))
  const ctx = out.getContext('2d')
  ctx.imageSmoothingEnabled = true
  ctx.imageSmoothingQuality = 'high'
  ctx.clearRect(0, 0, out.width, out.height)
  ctx.drawImage(canvas, 0, 0, out.width, out.height)
  return out
}

function exportCropResult(out, angle, meta) {
  const wantPng = !!meta?.hasTransparent
  const normalized = normalizeStampCanvasSize(out, meta?.longEdge ?? 1600)
  return new Promise((resolve, reject) => {
    normalized.toBlob(
      (b) => {
        if (!b) {
          reject(new Error('裁剪导出失败'))
          return
        }
        resolve({
          blob: b,
          width: normalized.width,
          height: normalized.height,
          previewUrl: URL.createObjectURL(b),
          rect: { x: 0, y: 0, w: normalized.width, h: normalized.height },
          norm: { x: 0, y: 0, w: 1, h: 1 },
          angle,
          ...meta,
          hasTransparent: wantPng
        })
      },
      wantPng ? 'image/png' : 'image/jpeg',
      wantPng ? undefined : 0.93
    )
  })
}

function cropByFrameOrQuad(canvas, frame) {
  if (!frame?.quad || frame.quad.length !== 4) return { out: null, angle: 0 }

  let angle = clampSkewAngle(frame.angle || 0)
  const axisAligned = isQuadAxisAligned(frame.quad)
  let rough = null

  // 倾斜透视四边形：直接 warp；轴对齐框必须先按 angle 旋转，否则会丢掉倾角
  if (!axisAligned) {
    const warped = warpStampByQuad(canvas, frame.quad)
    if (warped?.canvas) {
      rough = warped.canvas
      angle = clampSkewAngle(warped.angle || angle)
    }
  }

  if (!rough) {
    const w = canvas.width
    const h = canvas.height
    const work = Math.abs(angle) >= 0.25 ? rotateCanvas(canvas, angle) : canvas
    const nw = work.width
    const nh = work.height
    const mapped = frame.quad.map((p) => mapPointAfterRotate(p.x, p.y, w, h, nw, nh, angle))
    let minX = Infinity
    let minY = Infinity
    let maxX = -Infinity
    let maxY = -Infinity
    for (const p of mapped) {
      if (p.x < minX) minX = p.x
      if (p.y < minY) minY = p.y
      if (p.x > maxX) maxX = p.x
      if (p.y > maxY) maxY = p.y
    }
    const bw = Math.max(8, maxX - minX)
    const bh = Math.max(8, maxY - minY)
    const m = Math.max(2, Math.round(Math.max(bw, bh) * 0.012))
    rough = cropCanvas(
      work,
      Math.max(0, Math.floor(minX) - m),
      Math.max(0, Math.floor(minY) - m),
      Math.min(nw, Math.ceil(maxX) + m) - Math.max(0, Math.floor(minX) - m),
      Math.min(nh, Math.ceil(maxY) + m) - Math.max(0, Math.floor(minY) - m)
    )
  }

  // 黑底抠齿孔（本地回退也要出透明 PNG）+ 阅读正向扶正
  const cut = cutoutStampOnBlack(rough)
  const uprighted = uprightStampCanvas(cut.canvas || rough)
  return {
    out: uprighted.canvas,
    angle: angle + (uprighted.rot || 0),
    hasTransparent: !!cut.hasTransparent
  }
}

/** 后端 xyxy + angleDeg → 裁切用 frame（坐标系与当前 canvas 一致） */
function framesFromServerRegions(regions, srcW, srcH, canvasW, canvasH) {
  if (!regions?.length || !srcW || !srcH) return []
  const sx = canvasW / srcW
  const sy = canvasH / srcH
  const frames = []
  for (const r of regions) {
    let x1 = Number(r.x1) * sx
    let y1 = Number(r.y1) * sy
    let x2 = Number(r.x2) * sx
    let y2 = Number(r.y2) * sy
    if (![x1, y1, x2, y2].every(Number.isFinite) || x2 - x1 < 8 || y2 - y1 < 8) continue
    const bw = x2 - x1
    const bh = y2 - y1
    // 只微扩齿孔余量，避免吃进邻票
    const expand = 0.008
    x1 = Math.max(0, x1 - bw * expand)
    y1 = Math.max(0, y1 - bh * expand)
    x2 = Math.min(canvasW, x2 + bw * expand)
    y2 = Math.min(canvasH, y2 + bh * expand)
    const edgeDeg = Number(r.angleDeg) || 0
    const angle = clampSkewAngle(-edgeDeg)
    frames.push({
      quad: orderQuadStable([
        { x: x1, y: y1 },
        { x: x2, y: y1 },
        { x: x2, y: y2 },
        { x: x1, y: y2 }
      ]),
      angle,
      edgeDeg,
      score: Number(r.score) || 0
    })
  }
  return frames
}

function partSourceName(sourceName, index, total, forceExt) {
  let name = sourceName || 'stamp.jpg'
  if (forceExt) {
    name = /\.[^.]+$/.test(name) ? name.replace(/\.[^.]+$/, forceExt) : `${name}${forceExt}`
  }
  if (total <= 1) return name
  return /\.[^.]+$/.test(name)
    ? name.replace(/(\.[^.]+)$/, `-${index + 1}$1`)
    : `${name}-${index + 1}${forceExt || '.jpg'}`
}

function base64ToBlob(b64, mime = 'image/jpeg') {
  const bin = atob(b64)
  const arr = new Uint8Array(bin.length)
  for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i)
  return new Blob([arr], { type: mime || 'image/jpeg' })
}

/** 优先使用服务端透明 PNG（保留齿孔）；兼容仅 JPEG 的旧响应 */
async function exportServerCropsAsItems(crops, metaBase, sourceName, engine) {
  if (!crops?.length) return []
  const items = []
  const total = crops.length
  const nat = metaBase?.naturalSize || { w: 0, h: 0 }
  for (let i = 0; i < total; i++) {
    const c = crops[i]
    const hasAlpha = !!(c?.transparentData)
    if (!hasAlpha && !c?.data) continue
    const mime = hasAlpha ? c.transparentMime || 'image/png' : c.mime || 'image/jpeg'
    const blob = base64ToBlob(hasAlpha ? c.transparentData : c.data, mime)
    const rectifiedBlob =
      hasAlpha && c.data ? base64ToBlob(c.data, c.mime || 'image/jpeg') : null
    const maskBlob = c.maskData ? base64ToBlob(c.maskData, c.maskMime || 'image/png') : null
    const previewUrl = URL.createObjectURL(blob)
    let editQuad = null
    if (Array.isArray(c.bbox) && c.bbox.length === 4) {
      const [x1, y1, x2, y2] = c.bbox.map(Number)
      editQuad = quadFromBBox(x1, y1, x2, y2, Number(c.angleDeg) || 0)
    } else if (nat.w && nat.h) {
      // 无 bbox 时用整图估一个居中框，便于手动拖
      const m = Math.min(nat.w, nat.h) * 0.08
      editQuad = quadFromBBox(m, m, nat.w - m, nat.h - m, 0)
    }
    items.push({
      blob,
      rectifiedBlob,
      maskBlob,
      width: Number(c.width) || 0,
      height: Number(c.height) || 0,
      previewUrl,
      rect: { x: 0, y: 0, w: Number(c.width) || 0, h: Number(c.height) || 0 },
      norm: { x: 0, y: 0, w: 1, h: 1 },
      angle: Number(c.angleDeg) || 0,
      confidence: Number(c.confidence) || undefined,
      needReview: !!c.needReview,
      quality: c.quality || null,
      hasTransparent: hasAlpha,
      editQuad,
      initialQuad: editQuad ? cloneQuad(editQuad) : null,
      ...metaBase,
      sourceName: partSourceName(sourceName, i, total, hasAlpha ? '.png' : undefined),
      partIndex: total > 1 ? i : undefined,
      partTotal: total > 1 ? total : undefined,
      detectEngine: engine || 'server-crop'
    })
  }
  return items
}

async function exportFramesAsItems(canvas, frames, metaBase, sourceName, engine) {
  const items = []
  const total = frames.length
  const sx = (metaBase?.naturalSize?.w || canvas.width) / canvas.width
  const sy = (metaBase?.naturalSize?.h || canvas.height) / canvas.height
  for (let i = 0; i < total; i++) {
    const frame = frames[i]
    const { out, angle, hasTransparent } = cropByFrameOrQuad(canvas, frame)
    if (!out) continue
    const editQuad =
      frame?.quad?.length === 4
        ? orderQuadStable(
            frame.quad.map((p) => ({
              x: p.x * sx,
              y: p.y * sy
            }))
          )
        : null
    const item = await exportCropResult(out, angle, {
      ...metaBase,
      sourceName: partSourceName(sourceName, i, total, hasTransparent ? '.png' : undefined),
      partIndex: total > 1 ? i : undefined,
      partTotal: total > 1 ? total : undefined,
      detectEngine: engine || 'local',
      editQuad,
      initialQuad: editQuad ? cloneQuad(editQuad) : null,
      hasTransparent: !!hasTransparent
    })
    items.push(item)
  }
  return items
}

/**
 * 自动裁剪：支持一图多枚。返回 { items: CropResult[] }
 * 优先后端多框检测 + 黑底齿孔抠图；失败回退本地启发式。
 * @param {File|Blob|string} fileOrUrl
 * @param {{ maxEdge?: number, skipServer?: boolean }} opts
 */
export async function autoCropStamps(fileOrUrl, opts = {}) {
  const maxEdge = opts.maxEdge ?? 2400
  let objectUrl = null
  let src = fileOrUrl
  if (typeof fileOrUrl !== 'string') {
    objectUrl = URL.createObjectURL(fileOrUrl)
    src = objectUrl
  }
  try {
    const img = await loadImage(src)
    const scale = Math.min(1, maxEdge / Math.max(img.width, img.height))
    const w = Math.max(8, Math.round(img.width * scale))
    const h = Math.max(8, Math.round(img.height * scale))
    const sourceName = (typeof fileOrUrl !== 'string' && fileOrUrl.name) || 'stamp.jpg'
    const metaBase = {
      analysisSize: { w, h },
      naturalSize: { w: img.width, h: img.height },
      sourceName
    }

    const canvas = document.createElement('canvas')
    canvas.width = w
    canvas.height = h
    const ctx = canvas.getContext('2d', { willReadFrequently: true })
    ctx.drawImage(img, 0, 0, w, h)
    const { data } = ctx.getImageData(0, 0, w, h)

    // 0) 后端模型检测（仅 File/Blob）——保留全部枚
    if (!opts.skipServer && typeof fileOrUrl !== 'string' && typeof FormData !== 'undefined') {
      try {
        const { detectStamps } = await import('@/api/stamps/detect')
        const res = await detectStamps(fileOrUrl)
        const payload = res?.data || res
        const serverCrops = payload?.crops || []
        if (serverCrops.length >= 1) {
          const items = await exportServerCropsAsItems(
            serverCrops,
            metaBase,
            sourceName,
            `${payload?.engine || 'server'}-crop`
          )
          if (items.length) return { items }
        }
        const serverRegions = payload?.regions || []
        const frames = framesFromServerRegions(
          serverRegions,
          payload?.width || img.width,
          payload?.height || img.height,
          w,
          h
        )
        if (frames.length >= 1) {
          const items = await exportFramesAsItems(
            canvas,
            frames,
            metaBase,
            sourceName,
            payload?.engine || 'server'
          )
          if (items.length) return { items }
        }
      } catch {
        // 服务不可用 → 本地回退
      }
    }

    // 1) 本地多枚区域
    const regions = detectStampRegions(data, w, h)
    if (regions.length >= 2) {
      const items = await exportFramesAsItems(canvas, regions, metaBase, sourceName, 'local-multi')
      if (items.length >= 2) return { items }
    }

    // 2) 单枚：黑底亮岛优先，禁止印刷框锁到彩色人物竖条
    const paper = analyzeStampPaper(data, w, h)
    let frame = null
    if (paper.darkFrac > 0.12) {
      frame = detectDarkPaperQuad(data, w, h)
      if (!frame && regions.length === 1) frame = regions[0]
    } else {
      if (regions.length === 1) frame = regions[0]
      if (!frame) frame = detectFrameQuad(data, w, h)
      if (!frame) {
        const rough = detectStampRect(data, w, h)
        const pad = Math.round(Math.max(rough.w, rough.h) * 0.25)
        const rx0 = Math.max(0, rough.x - pad)
        const ry0 = Math.max(0, rough.y - pad)
        const rw = Math.min(w, rough.x + rough.w + pad) - rx0
        const rh = Math.min(h, rough.y + rough.h + pad) - ry0
        const roi = ctx.getImageData(rx0, ry0, rw, rh)
        const local = detectFrameQuad(roi.data, rw, rh)
        if (local?.quad) {
          frame = {
            ...local,
            quad: local.quad.map((p) => ({ x: p.x + rx0, y: p.y + ry0 }))
          }
        }
      }
    }

    if (!frame) {
      const m = Math.round(Math.min(w, h) * 0.02)
      frame = {
        quad: [
          { x: m, y: m },
          { x: w - 1 - m, y: m },
          { x: w - 1 - m, y: h - 1 - m },
          { x: m, y: h - 1 - m }
        ],
        angle: 0
      }
    }

    let { out, angle, hasTransparent } = cropByFrameOrQuad(canvas, frame)
    if (!out) {
      let rect = detectStampRect(data, w, h)
      rect = tightenRectByBody(data, w, h, rect)
      out = cropCanvas(canvas, rect.x, rect.y, rect.w, rect.h)
      const cut = cutoutStampOnBlack(out)
      const uprighted = uprightStampCanvas(cut.canvas || out)
      out = uprighted.canvas
      hasTransparent = !!cut.hasTransparent
      angle = uprighted.rot || 0
      frame = {
        quad: [
          { x: rect.x, y: rect.y },
          { x: rect.x + rect.w, y: rect.y },
          { x: rect.x + rect.w, y: rect.y + rect.h },
          { x: rect.x, y: rect.y + rect.h }
        ],
        angle: 0
      }
    }
    const sx = img.width / w
    const sy = img.height / h
    const editQuad =
      frame?.quad?.length === 4
        ? orderQuadStable(frame.quad.map((p) => ({ x: p.x * sx, y: p.y * sy })))
        : quadFromBBox(img.width * 0.08, img.height * 0.08, img.width * 0.92, img.height * 0.92)
    const item = await exportCropResult(out, angle, {
      ...metaBase,
      sourceName: partSourceName(sourceName, 0, 1, hasTransparent ? '.png' : undefined),
      detectEngine: 'local',
      editQuad,
      initialQuad: cloneQuad(editQuad),
      hasTransparent: !!hasTransparent
    })
    return { items: [item] }
  } finally {
    if (objectUrl) URL.revokeObjectURL(objectUrl)
  }
}

/**
 * @param {File|Blob|string} fileOrUrl
 * @param {{ maxEdge?: number }} opts
 */
export async function autoCropStamp(fileOrUrl, opts = {}) {
  const { items } = await autoCropStamps(fileOrUrl, opts)
  if (!items?.length) throw new Error('未识别到票面')
  return items[0]
}

export function revokeCropPreview(result) {
  if (result?.previewUrl) URL.revokeObjectURL(result.previewUrl)
}

/**
 * 将已有裁切 blob 规范到统一长边（覆盖服务端原图分辨率差异）
 */
export async function normalizeCropBlob(blob, opts = {}) {
  if (!blob) return null
  const longEdge = opts.longEdge ?? 1600
  const url = URL.createObjectURL(blob)
  try {
    const img = await loadImage(url)
    const canvas = document.createElement('canvas')
    canvas.width = img.width
    canvas.height = img.height
    canvas.getContext('2d').drawImage(img, 0, 0)
    const out = normalizeStampCanvasSize(canvas, longEdge)
    if (out.width === canvas.width && out.height === canvas.height) {
      return {
        blob,
        width: canvas.width,
        height: canvas.height,
        previewUrl: null,
        hasTransparent: (blob.type || '').includes('png')
      }
    }
    const asPng = (blob.type || '').includes('png')
    const next = await new Promise((resolve, reject) => {
      out.toBlob(
        (b) => (b ? resolve(b) : reject(new Error('规范化导出失败'))),
        asPng ? 'image/png' : 'image/jpeg',
        asPng ? undefined : 0.93
      )
    })
    return {
      blob: next,
      width: out.width,
      height: out.height,
      previewUrl: URL.createObjectURL(next),
      hasTransparent: asPng
    }
  } finally {
    URL.revokeObjectURL(url)
  }
}

// 兼容旧调用（已不再依赖 vue-cropper）
export function applyNormToCropper() {
  return false
}

/**
 * 日记页图层模型：归一化坐标 0–1。
 * - space:'page'（默认）：单页坐标
 * - space:'spread'：整幅对开坐标（可跨订口，文字可放中间）
 *
 * 贴图建议用 space:'page'：对开显示时由 layerToSpread 映射，避免 spread 宽高比算错。
 */

import { getFormat } from '@/utils/spektra/formats'
import { renderFilmStrip } from '@/utils/spektra/renderStrip'
import { getStockPreset, presetKey } from '@/utils/spektra/stocks'
import {
  DIARY_TEXT_FONTS,
  ensureDiaryFonts,
  resolveTextFontCss
} from './diaryFonts.js'
import { drawSpreadTapeOnPage, drawTapeLayerOnCtx } from './maskingTape.js'
import {
  drawSpreadTicketOnPage,
  drawTicketLayerOnCtx,
  ensureTicketBake
} from './trainTicket.js'

export { DIARY_TEXT_FONTS, ensureDiaryFonts, resolveTextFontCss }

/** A5 单页宽高比（宽/高），用于把图片像素比换成页内归一化 h */
export const PAGE_ASPECT = 148 / 210

const FILM_STOCK_KEY = 'album.filmStockPreset'

/** 与相册共用的胶片片种（localStorage） */
export function readAlbumFilmStockId() {
  try {
    const v = localStorage.getItem(FILM_STOCK_KEY)
    const p = getStockPreset(v || presetKey('kodak_portra_400', '135'))
    return presetKey(p.id, p.formatId)
  } catch {
    return presetKey('kodak_portra_400', '135')
  }
}

/**
 * 胶片外框显示宽高比（含上下片基），与 FilmFrame / renderFilmStrip 输出一致。
 * @param {number} photoAspect 照片宽/高
 * @param {string} [stockId]
 */
export function filmStripAspect(photoAspect, stockId) {
  const preset = getStockPreset(stockId || readAlbumFilmStockId())
  const fmt = getFormat(preset.formatId)
  const marginAlong = fmt.perforated ? (fmt.along < 20 ? 0.45 : 0.85) : 1.7
  const canvasAlong = fmt.along + 2 * marginAlong
  const canvasAcross = fmt.filmW
  const pictureIsWide = (photoAspect || 1) >= 1
  const gateIsWide = fmt.along >= fmt.across
  const vertical = gateIsWide !== pictureIsWide
  return vertical ? canvasAcross / canvasAlong : canvasAlong / canvasAcross
}

export function filmFrameNo(layer) {
  const n = Number(layer?.photoId)
  if (Number.isFinite(n) && n > 0) return (n % 36) + 1
  const id = String(layer?.id || '')
  let h = 0
  for (let i = 0; i < id.length; i++) h = (h * 31 + id.charCodeAt(i)) >>> 0
  return (h % 36) + 1
}

export function emptyContent() {
  return { v: 1, layers: [] }
}

export function parseContent(raw) {
  if (!raw) return emptyContent()
  try {
    const obj = typeof raw === 'string' ? JSON.parse(raw) : raw
    if (!obj || !Array.isArray(obj.layers)) return emptyContent()
    return {
      v: obj.v || 1,
      layers: obj.layers.filter(Boolean).map(normalizeMediaLayer)
    }
  } catch {
    return emptyContent()
  }
}

/**
 * 修正贴图尺寸；跨订口的保持 space:spread（翻页时左右半幅分别烘焙），
 * 完全在一侧的用 page 坐标。
 */
/** 把贴图框钳在页面/对开内，禁止探出页缘 */
export function clampMediaRect(x, y, w, h, { maxW = 0.92, maxH = 0.85 } = {}) {
  let nw = Math.min(maxW, Math.max(0.08, w || 0.32))
  let nh = Math.min(maxH, Math.max(0.06, h || 0.28))
  if (nw > 1) nw = 1
  if (nh > 1) nh = 1
  const nx = Math.min(1 - nw, Math.max(0, x || 0))
  const ny = Math.min(1 - nh, Math.max(0, y || 0))
  return { x: nx, y: ny, w: nw, h: nh }
}

export function normalizeMediaLayer(layer) {
  if (!layer || layer.type !== 'media') return layer
  const aspect = layer.aspect && layer.aspect > 0 ? layer.aspect : 4 / 3
  const sizeOpts = { plain: layer.kind === 'sketch' }

  if (layer.space === 'spread') {
    let x0 = layer.x || 0
    let w0 = layer.w || 0.2
    // 旧 bug：对开宽被存得过大
    if (w0 > 0.5) w0 = 0.22
    w0 = Math.min(0.55, Math.max(0.08, w0))
    x0 = Math.min(1 - w0, Math.max(0, x0))
    const crosses = x0 < 0.5 && x0 + w0 > 0.5
    if (crosses) {
      const h0 = mediaHeightForWidth(w0, aspect, true, sizeOpts)
      const box = clampMediaRect(x0, layer.y || 0, w0, h0, { maxW: 0.55, maxH: 0.62 })
      return {
        ...layer,
        space: 'spread',
        ...box,
        aspect: layer.aspect && layer.aspect > 0 ? layer.aspect : null
      }
    }
    // 不跨缝：落到单页
    const side = x0 + w0 / 2 < 0.5 ? 'left' : 'right'
    let x = side === 'left' ? x0 * 2 : (x0 - 0.5) * 2
    let w = w0 * 2
    if (w > 0.72) w = 0.42
    w = Math.min(0.72, Math.max(0.16, w))
    x = Math.min(1 - w, Math.max(0, x))
    const h = mediaHeightForWidth(w, aspect, false, sizeOpts)
    const box = clampMediaRect(x, layer.y || 0, w, h)
    return {
      ...layer,
      space: 'page',
      ...box,
      aspect: layer.aspect && layer.aspect > 0 ? layer.aspect : null
    }
  }

  let x = Math.min(0.88, Math.max(0, layer.x || 0))
  let w = Math.min(0.85, Math.max(0.12, layer.w || 0.42))
  // 单页贴图伸出页缘（跨订口残留）：改成 spread，挂在对开坐标
  if (x + w > 1.02) {
    const sx = x * 0.5
    const sw = Math.min(0.55, w * 0.5)
    const sh = mediaHeightForWidth(sw, aspect, true, sizeOpts)
    const box = clampMediaRect(sx, layer.y || 0, sw, sh, { maxW: 0.55, maxH: 0.62 })
    return {
      ...layer,
      space: 'spread',
      ...box,
      aspect: layer.aspect && layer.aspect > 0 ? layer.aspect : null
    }
  }
  if (x + w > 1) w = Math.max(0.12, 1 - x)

  const expectH = mediaHeightForWidth(w, aspect, false, sizeOpts)
  const h = layer.h && layer.h > 0.05 ? layer.h : expectH
  const fixedH =
    layer.aspect && layer.aspect > 0 && Math.abs(h - expectH) / Math.max(expectH, 1e-6) > 0.25
      ? expectH
      : h
  const box = clampMediaRect(x, layer.y || 0, w, Math.min(0.72, Math.max(0.1, fixedH)))
  return {
    ...layer,
    space: 'page',
    ...box
  }
}

/** 按目标显示宽（归一化）与图片宽高比，计算页内/对开归一化高度（含胶片边框） */
export function mediaHeightForWidth(w, aspect, spread, options = {}) {
  const photoA = aspect > 0 ? aspect : 4 / 3
  // 简笔画贴纸不加胶片外框
  const a = options.plain ? photoA : filmStripAspect(photoA)
  if (spread) {
    // 视觉比 = (w * 2 * pageW) / (h * pageH) = a  →  h = 2*w*PAGE_ASPECT/a
    return Math.min(0.62, Math.max(0.1, (2 * w * PAGE_ASPECT) / a))
  }
  return Math.min(0.72, Math.max(0.1, (w * PAGE_ASPECT) / a))
}

export function mediaWidthForPage(spread) {
  // 单页约 40% 宽；对开坐标系下为单页一半 → 0.2
  return spread ? 0.2 : 0.42
}

export function serializeContent(content) {
  const c = content && Array.isArray(content.layers) ? content : emptyContent()
  return JSON.stringify({ v: c.v || 1, layers: c.layers })
}

export function hasContent(content) {
  return !!(content && Array.isArray(content.layers) && content.layers.length)
}

export function newId(prefix = 'l') {
  return `${prefix}_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 8)}`
}

/** pageNo(1-based) → Hobonichi face key */
export function pageToFaceKey(pageNo) {
  const sheetIdx = pageNo - 1
  if (sheetIdx < 0) return null
  const leafStart = sheetIdx - (sheetIdx % 2)
  const id = `p-${leafStart}`
  return sheetIdx % 2 === 0 ? `${id}-f` : `${id}-b`
}

/** 偶数页为左、奇数页为右；返回对开伙伴页码 */
export function partnerPageNo(pageNo) {
  if (!pageNo || pageNo < 1) return null
  return pageNo % 2 === 1 ? (pageNo > 1 ? pageNo - 1 : null) : pageNo + 1
}

export function pageSide(pageNo) {
  if (!pageNo) return null
  return pageNo % 2 === 1 ? 'right' : 'left'
}

/** 打开的对开：left/right 页码（封面内页等不可编辑则为 null） */
export function spreadPageNos(bookIndex, pageCount) {
  const total = Math.max(0, pageCount | 0)
  const idx = bookIndex | 0
  let left = null
  let right = null
  if (idx >= 2) {
    const n = (idx - 1) * 2
    if (n >= 1 && n <= total) left = n
  }
  if (idx >= 1) {
    const n = (idx - 1) * 2 + 1
    if (n >= 1 && n <= total) right = n
  }
  return { left, right }
}

export function pagePointToSpread(x, y, side, pressure) {
  const sx = side === 'left' ? x * 0.5 : 0.5 + x * 0.5
  return pressure != null ? [sx, y, pressure] : [sx, y]
}

/** 点压力；旧数据无第三维时视为中档 0.5 */
export function pointPressure(p) {
  if (!p || p[2] == null || Number.isNaN(p[2])) return 0.5
  return Math.min(1, Math.max(0.05, p[2]))
}

/** pressure 0.5 → 1× 基准宽（鼠标/旧笔迹不变）；轻压变细、重压变粗 */
export function pressureWidthScale(pressure) {
  const pr =
    pressure == null || Number.isNaN(pressure)
      ? 0.5
      : Math.min(1, Math.max(0.05, pressure))
  return 0.4 + pr * 1.2
}

/** 把单页 layer 映射到对开坐标 */
export function layerToSpread(layer, side) {
  if (!layer) return null
  if (layer.space === 'spread') {
    return {
      ...layer,
      _side: 'spread',
      _pageId: layer.id,
      _host: side,
      // 存盘 width 按单页；对开画布宽度约 2 倍，显示时减半
      width: layer.type === 'stroke' ? (layer.width || 0.004) * 0.5 : layer.width
    }
  }
  if (layer.type === 'stroke') {
    return {
      ...layer,
      _side: side,
      _pageId: layer.id,
      points: (layer.points || []).map((p) => pagePointToSpread(p[0], p[1], side, p[2])),
      width: (layer.width || 0.004) * 0.5
    }
  }
  if (layer.type === 'textbox') {
    return {
      ...layer,
      _side: side,
      _pageId: layer.id,
      x: side === 'left' ? (layer.x || 0) * 0.5 : 0.5 + (layer.x || 0) * 0.5,
      w: (layer.w || 0.4) * 0.5
    }
  }
  if (layer.type === 'media' || layer.type === 'ticket') {
    return {
      ...layer,
      _side: side,
      _pageId: layer.id,
      x: side === 'left' ? (layer.x || 0) * 0.5 : 0.5 + (layer.x || 0) * 0.5,
      w: (layer.w || (layer.type === 'ticket' ? 0.4 : 0.32)) * 0.5
    }
  }
  if (layer.type === 'tape') {
    return {
      ...layer,
      _side: side,
      _pageId: layer.id,
      x: side === 'left' ? (layer.x || 0) * 0.5 : 0.5 + (layer.x || 0) * 0.5,
      w: (layer.w || 0.12) * 0.5,
      h: layer.h || 0.058
    }
  }
  return { ...layer, _side: side, _pageId: layer.id }
}

/**
 * 合并左右页 → 对开显示 layers。
 * space:spread 只出现一次；旧版 _L/_R 拆笔尝试拼回。
 */
export function mergeSpreadLayers(leftContent, rightContent) {
  const out = []
  const seenSpread = new Set()
  const strokeParts = new Map() // baseId -> { L, R }

  function absorb(content, side) {
    for (const l of (content && content.layers) || []) {
      if (!l) continue
      if (l.space === 'spread') {
        if (seenSpread.has(l.id)) continue
        seenSpread.add(l.id)
        out.push(layerToSpread(l, side))
        continue
      }
      // 旧拆笔：id_L / id_R
      const m = typeof l.id === 'string' && l.id.match(/^(.*)_([LR])$/)
      if (l.type === 'stroke' && m) {
        const base = m[1]
        const part = m[2]
        if (!strokeParts.has(base)) strokeParts.set(base, {})
        strokeParts.get(base)[part] = { layer: l, side }
        continue
      }
      out.push(layerToSpread(l, side))
    }
  }

  absorb(leftContent, 'left')
  absorb(rightContent, 'right')

  for (const [base, parts] of strokeParts) {
    const pts = []
    const sample = (parts.L || parts.R).layer
    if (parts.L) {
      for (const p of parts.L.layer.points || []) pts.push(pagePointToSpread(p[0], p[1], 'left', p[2]))
    }
    if (parts.R) {
      for (const p of parts.R.layer.points || []) pts.push(pagePointToSpread(p[0], p[1], 'right', p[2]))
    }
    out.push({
      id: base,
      type: 'stroke',
      space: 'spread',
      tool: sample.tool || 'pen',
      color: sample.color || '#2B2A33',
      width: (sample.width || 0.004) * 0.5,
      points: pts,
      _side: 'spread',
      _pageId: base,
      _legacyParts: true
    })
  }
  return out.filter(Boolean)
}

export function simplifyStroke(points, minDist = 0.002) {
  if (!points || points.length <= 2) return points || []
  const out = [points[0]]
  for (let i = 1; i < points.length - 1; i++) {
    const a = out[out.length - 1]
    const b = points[i]
    const dx = b[0] - a[0]
    const dy = b[1] - a[1]
    if (dx * dx + dy * dy >= minDist * minDist) out.push(b)
  }
  out.push(points[points.length - 1])
  return out
}

export function hitTestStroke(layer, x, y, threshold = 0.012) {
  if (!layer || layer.type !== 'stroke' || !layer.points) return false
  const pts = layer.points
  const t = Math.max(threshold, (layer.width || 0.004) * 2.5)
  if (pts.length === 1) {
    return Math.hypot(x - pts[0][0], y - pts[0][1]) <= t
  }
  for (let i = 1; i < pts.length; i++) {
    if (distToSeg(x, y, pts[i - 1][0], pts[i - 1][1], pts[i][0], pts[i][1]) <= t) {
      return true
    }
  }
  return false
}

export function hitTestTextbox(layer, x, y) {
  if (!layer || layer.type !== 'textbox') return false
  const w = layer.w || 0.3
  const h = layer.h || 0.08
  return x >= layer.x && x <= layer.x + w && y >= layer.y && y <= layer.y + h
}

export function hitTestMedia(layer, x, y) {
  if (!layer || layer.type !== 'media') return false
  const w = layer.w || 0.32
  const h = layer.h || 0.28
  return x >= layer.x && x <= layer.x + w && y >= layer.y && y <= layer.y + h
}

export function hitTestTicket(layer, x, y) {
  if (!layer || layer.type !== 'ticket') return false
  const w = layer.w || 0.4
  const h = layer.h || 0.25
  return x >= layer.x && x <= layer.x + w && y >= layer.y && y <= layer.y + h
}

export {
  buildOverlayStack,
  hitTestTape,
  isLayerPinned,
  tapePinsLayer
} from './maskingTape.js'

/** 解析媒体相对路径为可请求 URL */
export function resolveMediaUrl(url) {
  if (!url) return ''
  if (/^https?:\/\//i.test(url) || url.startsWith('blob:') || url.startsWith('data:')) return url
  return (import.meta.env.VITE_APP_BASE_API || '') + url
}

/** 纸面烘焙用图片缓存 */
const mediaImageCache = new Map()

/**
 * 确保 URL 对应图片已加载；未就绪时返回 null 并触发加载，完成后 onReady。
 */
export function ensureMediaImage(url, onReady) {
  if (!url) return null
  const key = String(url)
  const cached = mediaImageCache.get(key)
  if (cached instanceof HTMLImageElement && cached.complete && cached.naturalWidth > 0) {
    return cached
  }
  if (cached === 'loading' || cached === 'error') return null
  mediaImageCache.set(key, 'loading')
  const img = new Image()
  img.decoding = 'async'
  img.onload = () => {
    mediaImageCache.set(key, img)
    onReady?.(img, key)
  }
  img.onerror = () => {
    mediaImageCache.set(key, 'error')
  }
  img.src = resolveMediaUrl(key)
  return null
}

/** 纸面烘焙用图：图片优先中图/原图；视频用封面缩略图 */
export function mediaBakeSrc(layer) {
  if (!layer) return ''
  if (layer.kind === 'video') return layer.thumbSrc || layer.src || ''
  // 切勿优先 thumbSrc：网格小图放大后会糊
  return layer.src || layer.thumbSrc || ''
}

function distToSeg(px, py, x1, y1, x2, y2) {
  const dx = x2 - x1
  const dy = y2 - y1
  const len2 = dx * dx + dy * dy
  if (len2 < 1e-12) return Math.hypot(px - x1, py - y1)
  let t = ((px - x1) * dx + (py - y1) * dy) / len2
  t = t < 0 ? 0 : t > 1 ? 1 : t
  return Math.hypot(px - (x1 + t * dx), py - (y1 + t * dy))
}

/**
 * 把 layers 画到纸面 canvas。
 * pageSide: 当前烘焙的是左/右页；会绘制本页 layers + 对开 space:spread 的半幅。
 * extraSpreadContent: 伙伴页上可能挂着的 spread 图层来源（通常是左页 content）
 * onMediaReady: 某张贴图首次加载完成时回调（用于触发重新烘焙）
 */
function isHiddenMediaLayer(layer, hideMediaId) {
  if (!hideMediaId || !layer) return false
  if (layer.type !== 'media' && layer.type !== 'ticket') return false
  return layer.id === hideMediaId || layer._pageId === hideMediaId
}

export function paintLayers(
  canvas,
  content,
  {
    skipTextbox = false,
    skipStroke = false,
    skipMedia = false,
    hideMediaId = null,
    pageSide: side = null,
    extraSpreadContent = null,
    onMediaReady = null
  } = {}
) {
  if (!canvas) return
  const g = canvas.getContext('2d')
  const W = canvas.width
  const H = canvas.height

  const pageLayers = (content && content.layers) || []
  for (const layer of pageLayers) {
    if (!layer) continue
    const hideThis = isHiddenMediaLayer(layer, hideMediaId)
    if (layer.space === 'spread') {
      if (side && layer.type === 'stroke' && !skipStroke) {
        drawSpreadStrokeOnPage(g, layer, W, H, side)
      } else if (side && layer.type === 'textbox' && !skipTextbox) {
        drawSpreadTextOnPage(g, layer, W, H, side)
      } else if (side && layer.type === 'media' && !skipMedia && !hideThis) {
        drawSpreadMediaOnPage(g, layer, W, H, side, onMediaReady)
      } else if (side && layer.type === 'ticket' && !skipMedia && !hideThis) {
        ensureTicketBake(layer, onMediaReady)
        drawSpreadTicketOnPage(g, layer, W, H, side)
      } else if (side && layer.type === 'tape' && !skipMedia) {
        drawSpreadTapeOnPage(g, layer, W, H, side, onMediaReady)
      } else if (!side) {
        if (layer.type === 'stroke' && !skipStroke) drawStroke(g, layer, W, H)
        else if (layer.type === 'textbox' && !skipTextbox) drawTextbox(g, layer, W, H)
        else if (layer.type === 'media' && !skipMedia && !hideThis) drawMedia(g, layer, W, H, onMediaReady)
        else if (layer.type === 'ticket' && !skipMedia && !hideThis) {
          ensureTicketBake(layer, onMediaReady)
          drawTicketLayerOnCtx(g, layer, W, H)
        } else if (layer.type === 'tape' && !skipMedia) {
          drawTapeLayerOnCtx(g, layer, W, H, onMediaReady)
        }
      }
      continue
    }
    if (layer.type === 'stroke' && !skipStroke) drawStroke(g, layer, W, H)
    else if (layer.type === 'textbox' && !skipTextbox) drawTextbox(g, layer, W, H)
    else if (layer.type === 'media' && !skipMedia && !hideThis) drawMedia(g, layer, W, H, onMediaReady)
    else if (layer.type === 'ticket' && !skipMedia && !hideThis) {
      ensureTicketBake(layer, onMediaReady)
      drawTicketLayerOnCtx(g, layer, W, H)
    } else if (layer.type === 'tape' && !skipMedia) {
      drawTapeLayerOnCtx(g, layer, W, H, onMediaReady)
    }
  }

  // 右页烘焙时，把左页里的 spread 图层半幅画上来
  if (side === 'right' && extraSpreadContent) {
    for (const layer of extraSpreadContent.layers || []) {
      if (!layer) continue
      const hideThis = isHiddenMediaLayer(layer, hideMediaId)
      if (layer.space === 'spread') {
        if (layer.type === 'stroke' && !skipStroke) drawSpreadStrokeOnPage(g, layer, W, H, 'right')
        else if (layer.type === 'textbox' && !skipTextbox) drawSpreadTextOnPage(g, layer, W, H, 'right')
        else if (layer.type === 'media' && !skipMedia && !hideThis) {
          drawSpreadMediaOnPage(g, layer, W, H, 'right', onMediaReady)
        } else if (layer.type === 'ticket' && !skipMedia && !hideThis) {
          ensureTicketBake(layer, onMediaReady)
          drawSpreadTicketOnPage(g, layer, W, H, 'right')
        } else if (layer.type === 'tape' && !skipMedia) {
          drawSpreadTapeOnPage(g, layer, W, H, 'right', onMediaReady)
        }
        continue
      }
      // 左页 page 贴图伸出右缘（旧数据）：把溢出部分画到右页
      if (layer.type === 'media' && !skipMedia && !hideThis) {
        const x = layer.x || 0
        const w = layer.w || 0
        if (x + w > 1.002) {
          drawMedia(
            g,
            { ...layer, x: x - 1, w },
            W,
            H,
            onMediaReady
          )
        }
      }
    }
  }
}

function strokePxWidth(layer, point, W, widthScale = 1) {
  const base = (layer.width || 0.004) * widthScale * W
  return Math.max(1, base * pressureWidthScale(pointPressure(point)))
}

function paintVariableStroke(g, layer, W, H, widthScale = 1) {
  const pts = layer.points
  if (!pts || !pts.length) return
  g.save()
  g.strokeStyle = layer.color || '#2B2A33'
  g.fillStyle = layer.color || '#2B2A33'
  g.lineCap = 'round'
  g.lineJoin = 'round'
  if (pts.length === 1) {
    const r = strokePxWidth(layer, pts[0], W, widthScale) / 2
    g.beginPath()
    g.arc(pts[0][0] * W, pts[0][1] * H, r, 0, Math.PI * 2)
    g.fill()
    g.restore()
    return
  }
  // 无压感数据：一条定宽 stroke，兼容旧笔迹且更省
  const hasPressure = pts.some((p) => p && p[2] != null)
  if (!hasPressure) {
    g.lineWidth = Math.max(1, (layer.width || 0.004) * widthScale * W)
    g.beginPath()
    g.moveTo(pts[0][0] * W, pts[0][1] * H)
    for (let i = 1; i < pts.length; i++) g.lineTo(pts[i][0] * W, pts[i][1] * H)
    g.stroke()
    g.restore()
    return
  }
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1]
    const b = pts[i]
    g.lineWidth = (strokePxWidth(layer, a, W, widthScale) + strokePxWidth(layer, b, W, widthScale)) / 2
    g.beginPath()
    g.moveTo(a[0] * W, a[1] * H)
    g.lineTo(b[0] * W, b[1] * H)
    g.stroke()
  }
  g.restore()
}

/** 覆盖层画笔（坐标已是画布 0–1） */
export function paintStrokeOnCtx(g, layer, W, H, widthScale = 1) {
  if (!layer || !layer.points || !layer.points.length) return
  paintVariableStroke(g, layer, W, H, widthScale)
}

/**
 * 把对开笔迹裁到单页再画。
 * 旧实现：丢掉另一侧点后仍按原序连线，并把订口交点塞到末尾 → 跨订口笔迹会拉成锯齿。
 * 现按边裁剪，只保留本侧连续段，段与段分开 stroke。
 */
function drawSpreadStrokeOnPage(g, layer, W, H, side) {
  const pts = layer.points || []
  if (!pts.length) return
  // 存盘 width 为页相对；spread 预览时 *0.5。烘焙用页相对。
  const width = layer.width || 0.004
  // 订口各多吃 1.5% 对开宽，左右重叠，避免跨页断缝
  const xMin = side === 'left' ? -Infinity : 0.5 - 0.015
  const xMax = side === 'left' ? 0.5 + 0.015 : Infinity

  function mapPoint(p) {
    const sx = p[0]
    const sy = p[1]
    const mapped =
      side === 'left'
        ? [Math.min(1.03, Math.max(0, sx * 2)), sy]
        : [Math.min(1, Math.max(-0.03, (sx - 0.5) * 2)), sy]
    if (p[2] != null) mapped.push(p[2])
    return mapped
  }

  function inside(sx) {
    return sx >= xMin && sx <= xMax
  }

  function lerpPoint(a, b, t) {
    const pt = [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
    if (a[2] != null || b[2] != null) {
      pt.push(pointPressure(a) + (pointPressure(b) - pointPressure(a)) * t)
    }
    return pt
  }

  /** 裁剪线段到本页 x 带，返回 [p0, p1] 或 null；保留压力插值 */
  function clipEdge(a, b) {
    const ax = a[0]
    const bx = b[0]
    const dx = bx - ax
    let t0 = 0
    let t1 = 1
    if (xMin !== -Infinity) {
      if (Math.abs(dx) < 1e-12) {
        if (ax < xMin) return null
      } else {
        const t = (xMin - ax) / dx
        if (dx > 0) t0 = Math.max(t0, t)
        else t1 = Math.min(t1, t)
      }
    }
    if (xMax !== Infinity) {
      if (Math.abs(dx) < 1e-12) {
        if (ax > xMax) return null
      } else {
        const t = (xMax - ax) / dx
        if (dx < 0) t0 = Math.max(t0, t)
        else t1 = Math.min(t1, t)
      }
    }
    if (t0 > t1) return null
    return [lerpPoint(a, b, t0), lerpPoint(a, b, t1)]
  }

  if (pts.length === 1) {
    if (!inside(pts[0][0])) return
    drawStroke(g, { ...layer, points: [mapPoint(pts[0])], width }, W, H)
    return
  }

  const segments = []
  let cur = []

  function sameMapped(p, q) {
    return Math.abs(p[0] - q[0]) < 1e-7 && Math.abs(p[1] - q[1]) < 1e-7
  }

  function pushMapped(p) {
    const m = mapPoint(p)
    if (cur.length && sameMapped(cur[cur.length - 1], m)) return
    cur.push(m)
  }

  function flush() {
    if (!cur.length) return
    segments.push(cur)
    cur = []
  }

  for (let i = 1; i < pts.length; i++) {
    const clipped = clipEdge(pts[i - 1], pts[i])
    if (!clipped) {
      flush()
      continue
    }
    const [p0, p1] = clipped
    if (!cur.length) {
      pushMapped(p0)
      pushMapped(p1)
      continue
    }
    const m0 = mapPoint(p0)
    if (!sameMapped(cur[cur.length - 1], m0)) {
      flush()
      pushMapped(p0)
    }
    pushMapped(p1)
  }
  flush()

  for (const seg of segments) {
    if (seg.length) drawStroke(g, { ...layer, points: seg, width }, W, H)
  }
}

function drawSpreadTextOnPage(g, layer, W, H, side) {
  const text = (layer.text || '').trim()
  if (!text) return
  // 对开文字：整框在 spread 坐标，烘焙时按半页裁剪绘制
  const x0 = layer.x || 0
  const y0 = layer.y || 0
  const w0 = layer.w || 0.4
  const pageX0 = side === 'left' ? 0 : 0.5
  const pageX1 = side === 'left' ? 0.5 : 1
  const overlapL = Math.max(x0, pageX0)
  const overlapR = Math.min(x0 + w0, pageX1)
  if (overlapR <= overlapL) return

  g.save()
  // 裁到本页对应的半幅（画布即单页）
  g.beginPath()
  g.rect(0, 0, W, H)
  g.clip()

  const fontPx = Math.max(10, (layer.fontSize || 0.035) * H)
  g.fillStyle = layer.color || '#2B2A33'
  // 必须带 family 名的引号串；中文字体未就绪时会回退，外层应在 ensureDiaryFonts 后再 bake
  g.font = `${fontPx}px ${resolveTextFontCss(layer.fontFamily)}`
  g.textBaseline = 'top'
  const lineH = fontPx * 1.35
  // 文字起点：spread → page
  const localX = side === 'left' ? x0 * 2 : (x0 - 0.5) * 2
  const boxW = w0 * 2 * W
  const lines = wrapText(g, text, Math.max(8, boxW))
  let cy = y0 * H
  for (const line of lines) {
    g.fillText(line, localX * W, cy)
    cy += lineH
  }
  g.restore()
}

function drawStroke(g, layer, W, H) {
  paintVariableStroke(g, layer, W, H, 1)
}

function drawTextbox(g, layer, W, H) {
  const text = (layer.text || '').trim()
  if (!text) return
  const x = (layer.x || 0) * W
  const y = (layer.y || 0) * H
  const boxW = Math.max(8, (layer.w || 0.4) * W)
  const fontPx = Math.max(10, (layer.fontSize || 0.035) * H)
  g.save()
  g.fillStyle = layer.color || '#2B2A33'
  g.font = `${fontPx}px ${resolveTextFontCss(layer.fontFamily)}`
  g.textBaseline = 'top'
  const lineH = fontPx * 1.35
  const lines = wrapText(g, text, boxW)
  let cy = y
  for (const line of lines) {
    g.fillText(line, x, cy)
    cy += lineH
  }
  g.restore()
}

/** 纸面烘焙用胶片合成缓存（按源图尺寸失效） */
const filmBakeCache = new Map()
const FILM_BAKE_CACHE_MAX = 48

function paintFilmStripCached(img, layer) {
  const nw = img.naturalWidth || img.width || 0
  const nh = img.naturalHeight || img.height || 0
  if (!nw || !nh) return null
  const stockId = readAlbumFilmStockId()
  const preset = getStockPreset(stockId)
  const frameNo = filmFrameNo(layer)
  const key = `${srcKey(img)}|${stockId}|${frameNo}|${nw}x${nh}|ht`
  const hit = filmBakeCache.get(key)
  if (hit) return hit

  const canvas = document.createElement('canvas')
  const result = renderFilmStrip(canvas, img, {
    stockId: preset.id,
    formatId: preset.formatId,
    frameNo,
    showBorder: true,
    showInfo: false,
    dateText: '',
    placeText: '',
    maxLongEdge: Math.min(1800, Math.max(nw, nh, 720)),
    holesTransparent: true
  })
  if (!result) return null
  if (filmBakeCache.size >= FILM_BAKE_CACHE_MAX) {
    const first = filmBakeCache.keys().next().value
    filmBakeCache.delete(first)
  }
  filmBakeCache.set(key, canvas)
  return canvas
}

function srcKey(img) {
  return img?.currentSrc || img?.src || ''
}

function drawMedia(g, layer, W, H, onMediaReady) {
  const x = (layer.x || 0) * W
  const y = (layer.y || 0) * H
  const boxW = Math.max(8, (layer.w || 0.32) * W)
  const boxH = Math.max(8, (layer.h || 0.28) * H)
  const rot = layer.rot || 0
  const src = mediaBakeSrc(layer)
  let img = ensureMediaImage(src, onMediaReady)
  let soft = false
  // 大图未就绪时先用缩略图占位，避免翻页纸面长时间灰块
  if (!img && layer.kind !== 'video') {
    const thumb = layer.thumbSrc || ''
    if (thumb && thumb !== src) {
      img = ensureMediaImage(thumb, onMediaReady)
      soft = !!img
    }
  }
  if (!img && layer.kind === 'video') {
    const thumb = layer.thumbSrc || ''
    if (thumb) img = ensureMediaImage(thumb, onMediaReady)
  }

  g.save()
  g.translate(x + boxW / 2, y + boxH / 2)
  if (rot) g.rotate(rot)
  g.translate(-boxW / 2, -boxH / 2)

  // 简笔画贴纸：透明 PNG 直接贴纸，不加胶片
  if (layer.kind === 'sketch') {
    g.shadowColor = 'rgba(40, 28, 16, 0.22)'
    g.shadowBlur = Math.max(3, boxW * 0.02)
    g.shadowOffsetX = 0.5
    g.shadowOffsetY = 1
    if (img) {
      if (soft) {
        g.save()
        g.filter = 'blur(4px)'
        drawContainImage(g, img, 0, 0, boxW, boxH)
        g.restore()
      } else {
        drawContainImage(g, img, 0, 0, boxW, boxH)
      }
    }
    g.shadowColor = 'transparent'
    g.restore()
    return
  }

  // 胶片外阴影（暗底，避免旧版奶油纸框发光感）
  g.shadowColor = 'rgba(20, 14, 8, 0.35)'
  g.shadowBlur = Math.max(4, boxW * 0.03)
  g.shadowOffsetX = 1
  g.shadowOffsetY = 2

  if (img) {
    const strip = paintFilmStripCached(img, layer)
    if (strip) {
      if (soft) {
        g.save()
        g.filter = 'blur(5px) saturate(0.92)'
        drawContainImage(g, strip, 0, 0, boxW, boxH)
        g.restore()
      } else {
        drawContainImage(g, strip, 0, 0, boxW, boxH)
      }
      g.shadowColor = 'transparent'
    } else {
      g.fillStyle = '#0e0b09'
      g.fillRect(0, 0, boxW, boxH)
      g.shadowColor = 'transparent'
      drawCoverImage(g, img, boxW * 0.06, boxH * 0.12, boxW * 0.88, boxH * 0.76)
    }
  } else {
    g.fillStyle = '#0e0b09'
    g.fillRect(0, 0, boxW, boxH)
    g.shadowColor = 'transparent'
  }

  if (layer.kind === 'video') {
    const r = Math.min(boxW, boxH) * 0.12
    const cx = boxW / 2
    const cy = boxH / 2
    g.fillStyle = 'rgba(8, 6, 4, 0.5)'
    g.beginPath()
    g.arc(cx, cy, r, 0, Math.PI * 2)
    g.fill()
    g.fillStyle = '#F6F4F0'
    g.beginPath()
    g.moveTo(cx - r * 0.28, cy - r * 0.42)
    g.lineTo(cx - r * 0.28, cy + r * 0.42)
    g.lineTo(cx + r * 0.48, cy)
    g.closePath()
    g.fill()
  }
  g.restore()
}

function drawContainImage(g, img, x, y, w, h) {
  const iw = img.naturalWidth || img.width || 1
  const ih = img.naturalHeight || img.height || 1
  const scale = Math.min(w / iw, h / ih)
  const dw = iw * scale
  const dh = ih * scale
  const dx = x + (w - dw) / 2
  const dy = y + (h - dh) / 2
  g.imageSmoothingEnabled = true
  g.imageSmoothingQuality = 'high'
  // 不铺底色：齿孔 alpha 与未铺满区域都透出纸面
  g.drawImage(img, dx, dy, dw, dh)
}

function drawSpreadMediaOnPage(g, layer, W, H, side, onMediaReady) {
  const x0 = layer.x || 0
  const y0 = layer.y || 0
  const w0 = layer.w || 0.32
  const h0 = layer.h || 0.28
  const pageX0 = side === 'left' ? 0 : 0.5
  const pageX1 = side === 'left' ? 0.5 : 1
  const overlapL = Math.max(x0, pageX0)
  const overlapR = Math.min(x0 + w0, pageX1)
  if (overlapR <= overlapL) return

  // 整框按对开→单页映射后绘制，画布自然裁掉另一半，左右页拼成完整贴图
  const local = {
    ...layer,
    x: side === 'left' ? x0 * 2 : (x0 - 0.5) * 2,
    w: w0 * 2,
    y: y0,
    h: h0
  }
  g.save()
  g.beginPath()
  g.rect(0, 0, W, H)
  g.clip()
  drawMedia(g, local, W, H, onMediaReady)
  g.restore()
}

function drawCoverImage(g, img, x, y, w, h) {
  const iw = img.naturalWidth || img.width || 1
  const ih = img.naturalHeight || img.height || 1
  const scale = Math.max(w / iw, h / ih)
  const dw = iw * scale
  const dh = ih * scale
  const dx = x + (w - dw) / 2
  const dy = y + (h - dh) / 2
  g.save()
  g.beginPath()
  g.rect(x, y, w, h)
  g.clip()
  g.imageSmoothingEnabled = true
  g.imageSmoothingQuality = 'high'
  g.drawImage(img, dx, dy, dw, dh)
  g.restore()
}

function wrapText(g, text, maxW) {
  const paragraphs = String(text).split(/\n/)
  const lines = []
  for (const para of paragraphs) {
    if (!para) {
      lines.push('')
      continue
    }
    let line = ''
    for (const ch of para) {
      const test = line + ch
      if (g.measureText(test).width > maxW && line) {
        lines.push(line)
        line = ch
      } else {
        line = test
      }
    }
    if (line) lines.push(line)
  }
  return lines.length ? lines : ['']
}

/**
 * 页级笔迹栅格层：WebGL 画完后烘焙成一张图，翻页只 drawImage。
 * { type:'inkRaster', id, space:'page'|'spread', src:dataUrl, x:0, y:0, w:1, h:1 }
 */

const INK_ID_PAGE = 'ink_raster_page'
const INK_ID_SPREAD = 'ink_raster_spread'

export function inkRasterId(space = 'page') {
  return space === 'spread' ? INK_ID_SPREAD : INK_ID_PAGE
}

export function findInkRaster(layers, space = 'page') {
  const id = inkRasterId(space)
  return (layers || []).find((l) => l && l.type === 'inkRaster' && l.id === id) || null
}

export function upsertInkRaster(layers, { src, space = 'page' }) {
  const id = inkRasterId(space)
  const next = (layers || []).filter((l) => !(l && l.type === 'inkRaster' && l.id === id))
  if (src) {
    next.push({
      id,
      type: 'inkRaster',
      space,
      src,
      x: 0,
      y: 0,
      w: 1,
      h: 1
    })
  }
  return next
}

const imgCache = new Map()

export function loadInkImage(src) {
  if (!src) return Promise.resolve(null)
  const hit = imgCache.get(src)
  if (hit?.complete) return Promise.resolve(hit)
  return new Promise((resolve) => {
    const img = new Image()
    img.decoding = 'async'
    img.onload = () => {
      imgCache.set(src, img)
      resolve(img)
    }
    img.onerror = () => resolve(null)
    img.src = src
    if (hit) imgCache.set(src, img)
  })
}

/** 同步预热缓存，避免翻页首次 bake 时 ink 还没 decode */
export function warmInkCache(src) {
  if (!src) return Promise.resolve(null)
  const hit = imgCache.get(src)
  if (hit?.complete) return Promise.resolve(hit)
  return loadInkImage(src)
}

/** 同步画：若已缓存则画，否则异步加载后回调 */
export function drawInkRasterOnCtx(g, layer, W, H, onReady) {
  if (!g || !layer?.src) return
  const cached = imgCache.get(layer.src)
  if (cached?.complete) {
    const x = (layer.x || 0) * W
    const y = (layer.y || 0) * H
    const w = (layer.w || 1) * W
    const h = (layer.h || 1) * H
    g.drawImage(cached, x, y, w, h)
    return
  }
  loadInkImage(layer.src).then((img) => {
    if (img && onReady) onReady()
  })
}

export function drawSpreadInkRasterOnPage(g, layer, W, H, side, onReady) {
  if (!g || !layer?.src) return
  const cached = imgCache.get(layer.src)
  const drawHalf = (img) => {
    // spread 图是整幅；单页烘焙取左/右半
    const sw = img.naturalWidth || img.width
    const sh = img.naturalHeight || img.height
    const half = sw / 2
    const sx = side === 'right' ? half : 0
    g.drawImage(img, sx, 0, half, sh, 0, 0, W, H)
  }
  if (cached?.complete) {
    drawHalf(cached)
    return
  }
  loadInkImage(layer.src).then((img) => {
    if (img && onReady) onReady()
  })
}

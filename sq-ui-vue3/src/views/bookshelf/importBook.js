let pdfjsReady = null

async function getPdfjs() {
  if (!pdfjsReady) {
    pdfjsReady = (async () => {
      const pdfjs = await import('pdfjs-dist')
      const worker = await import('pdfjs-dist/build/pdf.worker.min.mjs?url')
      pdfjs.GlobalWorkerOptions.workerSrc = worker.default
      return pdfjs
    })()
  }
  return pdfjsReady
}

const ALLOWED_EXT = new Set([
  'epub',
  'pdf',
  'txt',
  'mobi',
  'azw',
  'azw3',
  'fb2',
  'docx',
  'rtf',
  'jpg',
  'jpeg',
  'png',
  'webp'
])

const COVER_W = 420
const COVER_H = 600
const SPINE_H = 420

const EXT_PALETTE = {
  pdf: ['#2c2c2e', '#3a3a3c', '#1c1c1e'],
  epub: ['#1e3a5f', '#2a4a73', '#152a45'],
  txt: ['#3d3d5c', '#50507a', '#2a2a40'],
  mobi: ['#5c4033', '#7a5645', '#3e2b22'],
  azw: ['#5c4033', '#7a5645', '#3e2b22'],
  azw3: ['#5c4033', '#7a5645', '#3e2b22'],
  fb2: ['#2f4f4f', '#3d6363', '#203838'],
  docx: ['#1e3a5f', '#2a4a73', '#152a45'],
  rtf: ['#3d3d5c', '#50507a', '#2a2a40'],
  default: ['#2c2c2e', '#3a3a3c', '#1c1c1e']
}

const JUNK_PAREN_RE = /^(z-library|z-lib\.sk|1lib\.sk|z-lib\.se|zlib|pdf|epub|mobi)$/i

export function parseFileName(file) {
  const name = file.name || '未命名'
  const dot = name.lastIndexOf('.')
  const rawTitle = dot > 0 ? name.slice(0, dot) : name
  const ext = (dot > 0 ? name.slice(dot + 1) : '').toLowerCase()
  return { title: normalizeBookTitle(rawTitle), ext, rawTitle }
}

/** 去掉网盘/库站点噪声；主名只剩 _ 时回退括号内有意义文案（如出版社） */
export function normalizeBookTitle(title) {
  const raw = String(title || '').trim()
  if (!raw) return '未命名'
  const parens = []
  raw.replace(/[（(]([^）)]+)[）)]/g, (_, inner) => {
    const t = String(inner || '').trim()
    if (t && !JUNK_PAREN_RE.test(t)) parens.push(t)
    return ''
  })
  let main = raw
    .replace(/[（(][^）)]*[）)]/g, ' ')
    .replace(/\[.*?\]/g, ' ')
    .replace(/Z-Library/gi, ' ')
    .replace(/限美|Pdg2Pic/gi, ' ')
    .replace(/[._]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
  if (!main || /^[\s_\-·.]+$/.test(main)) {
    main = parens[0] || '未命名'
  }
  return main
}

export function isImportableFile(file) {
  const { ext } = parseFileName(file)
  return ALLOWED_EXT.has(ext)
}

export function shortTitle(title, maxLen = 10) {
  const raw = String(title || '').trim()
  const parens = []
  raw.replace(/[（(]([^）)]+)[）)]/g, (_, inner) => {
    const t = String(inner || '').trim()
    if (t && !JUNK_PAREN_RE.test(t)) parens.push(t)
    return ''
  })
  let cleaned = raw
    .replace(/[（(].*?[）)]/g, '')
    .replace(/\[.*?]/g, '')
    .replace(/《|》/g, '')
    .replace(/Z-Library/gi, '')
    .replace(/限美|Pdg2Pic/gi, '')
    .replace(/[._\-]+/g, '·')
    .replace(/\s+/g, '')
    .replace(/·+/g, '·')
    .replace(/^·|·$/g, '')
    .trim()
  if (!cleaned || /^[·_\-.]+$/.test(cleaned)) {
    cleaned = (parens[0] || '').replace(/\s+/g, '')
  }
  if (!cleaned) return '未命名'
  const n = Math.max(4, Math.min(14, maxLen | 0))
  return cleaned.length > n ? cleaned.slice(0, n) : cleaned
}

function canvasToBlob(canvas, type = 'image/png', quality) {
  return new Promise((resolve, reject) => {
    canvas.toBlob(
      (blob) => (blob ? resolve(blob) : reject(new Error('toBlob failed'))),
      type,
      quality
    )
  })
}

function blobToDataUrl(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(reader.result)
    reader.onerror = () => reject(reader.error)
    reader.readAsDataURL(blob)
  })
}

function loadImageFromBlob(blob) {
  return new Promise((resolve, reject) => {
    const url = URL.createObjectURL(blob)
    const img = new Image()
    img.onload = () => {
      URL.revokeObjectURL(url)
      resolve(img)
    }
    img.onerror = (e) => {
      URL.revokeObjectURL(url)
      reject(e)
    }
    img.src = url
  })
}

function rgbToHex(r, g, b) {
  return `#${[r, g, b].map((v) => v.toString(16).padStart(2, '0')).join('')}`
}

function luminance(r, g, b) {
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

export function sampleSpineColors(img, n = 3) {
  const c = document.createElement('canvas')
  c.width = 40
  c.height = 60
  const ctx = c.getContext('2d', { willReadFrequently: true })
  ctx.drawImage(img, 0, 0, 40, 60)
  const { data } = ctx.getImageData(0, 0, 40, 60)
  const buckets = new Map()
  for (let i = 0; i < data.length; i += 4) {
    const r = data[i]
    const g = data[i + 1]
    const b = data[i + 2]
    const key = `${(r / 24) | 0},${(g / 24) | 0},${(b / 24) | 0}`
    buckets.set(key, (buckets.get(key) || 0) + 1)
  }
  const ranked = [...buckets.entries()].sort((a, b) => b[1] - a[1])
  const cols = []
  for (const [key] of ranked) {
    const [rq, gq, bq] = key.split(',').map(Number)
    const r = Math.min(255, rq * 24 + 12)
    const g = Math.min(255, gq * 24 + 12)
    const b = Math.min(255, bq * 24 + 12)
    const lum = luminance(r, g, b)
    if (lum > 245 || lum < 12) continue
    cols.push(rgbToHex(r, g, b))
    if (cols.length >= n) break
  }
  if (!cols.length && ranked.length) {
    const [rq, gq, bq] = ranked[0][0].split(',').map(Number)
    cols.push(rgbToHex(rq * 24 + 12, gq * 24 + 12, bq * 24 + 12))
  }
  while (cols.length < 3) cols.push(cols[cols.length - 1] || '#333333')
  return cols
}

function isTextLight(colors) {
  const hex = colors[0] || '#333'
  const r = parseInt(hex.slice(1, 3), 16)
  const g = parseInt(hex.slice(3, 5), 16)
  const b = parseInt(hex.slice(5, 7), 16)
  return luminance(r, g, b) < 150
}

function hashSeed(str) {
  let h = 2166136261
  for (let i = 0; i < str.length; i++) {
    h ^= str.charCodeAt(i)
    h = Math.imul(h, 16777619)
  }
  return h >>> 0
}

function estimateSpineWidth(fileSize, ext) {
  // 按文件体积粗估厚度，贴近 Cmbok 本地导入观感
  const mb = Math.max(0.05, (fileSize || 0) / (1024 * 1024))
  let w = 12 + Math.round(Math.min(26, Math.sqrt(mb) * 7))
  if (ext === 'txt' || ext === 'rtf') w = Math.max(12, Math.round(w * 0.7))
  if (ext === 'pdf') w = Math.max(14, w)
  return Math.min(36, Math.max(12, w))
}

function estimateSpineHeight(seed) {
  return 150 + (seed % 60)
}

async function generateTextCover(title, ext) {
  const palette = EXT_PALETTE[ext] || EXT_PALETTE.default
  const canvas = document.createElement('canvas')
  canvas.width = COVER_W
  canvas.height = COVER_H
  const ctx = canvas.getContext('2d')
  const g = ctx.createLinearGradient(0, 0, COVER_W, COVER_H)
  g.addColorStop(0, palette[1])
  g.addColorStop(1, palette[0])
  ctx.fillStyle = g
  ctx.fillRect(0, 0, COVER_W, COVER_H)

  ctx.fillStyle = 'rgba(255,255,255,0.06)'
  ctx.fillRect(28, 28, COVER_W - 56, COVER_H - 56)

  const label = (ext || 'BOOK').toUpperCase()
  ctx.fillStyle = 'rgba(255,255,255,0.92)'
  ctx.font = '700 54px "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
  ctx.textAlign = 'center'
  ctx.fillText(label, COVER_W / 2, COVER_H * 0.42)

  const lines = wrapText(ctx, shortTitle(title) || '未命名', COVER_W - 80, 22)
  ctx.font = '500 22px "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
  ctx.fillStyle = 'rgba(255,255,255,0.78)'
  lines.slice(0, 4).forEach((line, i) => {
    ctx.fillText(line, COVER_W / 2, COVER_H * 0.55 + i * 30)
  })

  return canvasToBlob(canvas)
}

function wrapText(ctx, text, maxWidth, fontSize) {
  ctx.font = `${fontSize}px sans-serif`
  const chars = [...String(text)]
  const lines = []
  let cur = ''
  for (const ch of chars) {
    const next = cur + ch
    if (ctx.measureText(next).width > maxWidth && cur) {
      lines.push(cur)
      cur = ch
    } else {
      cur = next
    }
  }
  if (cur) lines.push(cur)
  return lines
}

async function normalizeCoverBlob(blob) {
  const img = await loadImageFromBlob(blob)
  const canvas = document.createElement('canvas')
  canvas.width = COVER_W
  canvas.height = COVER_H
  const ctx = canvas.getContext('2d')
  const scale = Math.max(COVER_W / img.width, COVER_H / img.height)
  const w = img.width * scale
  const h = img.height * scale
  ctx.drawImage(img, (COVER_W - w) / 2, (COVER_H - h) / 2, w, h)
  const outBlob = await canvasToBlob(canvas)
  return { blob: outBlob, img: await loadImageFromBlob(outBlob) }
}

async function extractPdfCover(file) {
  const pdfjs = await getPdfjs()
  const data = await file.arrayBuffer()
  const doc = await pdfjs.getDocument({ data }).promise
  try {
    const page = await doc.getPage(1)
    const viewport = page.getViewport({ scale: 1 })
    const scale = Math.min(2.2, Math.max(1.2, 900 / viewport.height))
    const vp = page.getViewport({ scale })
    const canvas = document.createElement('canvas')
    canvas.width = Math.round(vp.width)
    canvas.height = Math.round(vp.height)
    const ctx = canvas.getContext('2d')
    await page.render({ canvasContext: ctx, viewport: vp }).promise
    return canvasToBlob(canvas)
  } finally {
    await doc.destroy()
  }
}

function findZipLocalFile(buffer, nameHint) {
  const bytes = new Uint8Array(buffer)
  const view = new DataView(buffer)
  const decoder = new TextDecoder('utf-8')
  // 遍历 local file headers
  let offset = 0
  while (offset + 30 < bytes.length) {
    if (view.getUint32(offset, true) !== 0x04034b50) break
    const method = view.getUint16(offset + 8, true)
    const compSize = view.getUint32(offset + 18, true)
    const nameLen = view.getUint16(offset + 26, true)
    const extraLen = view.getUint16(offset + 28, true)
    const nameBytes = bytes.subarray(offset + 30, offset + 30 + nameLen)
    const name = decoder.decode(nameBytes).replace(/\\/g, '/')
    const dataStart = offset + 30 + nameLen + extraLen
    const dataEnd = dataStart + compSize
    const lower = name.toLowerCase()
    if (
      lower.includes(nameHint) &&
      (lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif'))
    ) {
      const compressed = bytes.subarray(dataStart, dataEnd)
      return { method, compressed, name }
    }
    offset = dataEnd
  }
  return null
}

async function inflateRaw(compressed) {
  if (typeof DecompressionStream === 'undefined') return null
  // ZIP deflate is raw deflate; browsers want deflate-raw
  const ds = new DecompressionStream('deflate-raw')
  const stream = new Blob([compressed]).stream().pipeThrough(ds)
  return new Response(stream).arrayBuffer()
}

async function extractEpubCover(file) {
  const buffer = await file.arrayBuffer()
  // 常见封面路径试探
  const hints = ['cover.jpg', 'cover.jpeg', 'cover.png', 'cover.webp', 'cover.']
  for (const hint of hints) {
    const hit = findZipLocalFile(buffer, hint)
    if (!hit) continue
    let raw = hit.compressed
    if (hit.method === 8) {
      const inflated = await inflateRaw(hit.compressed)
      if (!inflated) continue
      raw = new Uint8Array(inflated)
    } else if (hit.method !== 0) {
      continue
    }
    const type = hit.name.toLowerCase().endsWith('.png')
      ? 'image/png'
      : hit.name.toLowerCase().endsWith('.webp')
        ? 'image/webp'
        : 'image/jpeg'
    return new Blob([raw], { type })
  }
  return null
}

function isCjkChar(ch) {
  const code = ch.codePointAt(0)
  return (
    (code >= 0x3400 && code <= 0x9fff) ||
    (code >= 0xf900 && code <= 0xfaff) ||
    (code >= 0x3000 && code <= 0x303f) ||
    (code >= 0xff00 && code <= 0xffef)
  )
}

function mostlyCjk(text) {
  const chars = [...String(text || '')].filter((c) => c.trim())
  if (!chars.length) return false
  const cjk = chars.filter(isCjkChar).length
  return cjk / chars.length >= 0.4
}

function hexToRgb(hex) {
  const h = String(hex || '#333').replace('#', '')
  const full = h.length === 3 ? h.split('').map((c) => c + c).join('') : h.padEnd(6, '0')
  return [
    parseInt(full.slice(0, 2), 16) || 0,
    parseInt(full.slice(2, 4), 16) || 0,
    parseInt(full.slice(4, 6), 16) || 0
  ]
}

/**
 * 按书脊厚度算字号：薄书小字，厚书大字。
 * spineWidth 约 12–36；画布宽随厚度放大，字号占可用宽度 72%–88%。
 */
function spineTitleLayout(spineWidth, canvasW, canvasH, title) {
  const sw = Math.max(12, spineWidth || 18)
  // 薄书留边；厚书字几乎撑满宽度
  const padRatio = sw <= 15 ? 0.18 : sw <= 20 ? 0.12 : sw <= 26 ? 0.08 : 0.05
  const padX = Math.max(2, Math.round(canvasW * padRatio))
  const maxTextW = Math.max(10, canvasW - padX * 2)
  const maxTextH = Math.max(28, Math.round(canvasH * 0.78))
  // 字号随厚度明显拉开：薄约 70%，厚约 95%
  const fillRatio = sw <= 15 ? 0.7 : sw <= 20 ? 0.82 : sw <= 26 ? 0.9 : 0.95
  const baseSize = Math.max(11, Math.round(maxTextW * fillRatio))
  const maxChars = sw <= 15 ? 6 : sw <= 20 ? 8 : sw <= 26 ? 10 : 12
  const label = String(shortTitle(title, maxChars) || '').replace(/\s+/g, '')
  return { padX, maxTextW, maxTextH, baseSize, maxChars, label, centerX: Math.round(canvasW / 2) }
}

/**
 * 书脊竖排。汉字正立居中；字号随书脊厚度适配。
 */
function drawSpineTitle(ctx, w, h, title, textLight, spineWidth) {
  const layout = spineTitleLayout(spineWidth, w, h, title)
  const { maxTextW, maxTextH, baseSize, label, centerX } = layout
  if (!label) return

  const fill = textLight ? 'rgba(255,255,255,0.96)' : 'rgba(28,28,28,0.92)'
  ctx.fillStyle = fill

  if (mostlyCjk(label)) {
    const chars = [...label]
    let fontSize = baseSize
    let lineH = fontSize * 1.18
    while (fontSize > 9 && chars.length * lineH > maxTextH) {
      fontSize -= 1
      lineH = fontSize * 1.18
    }
    const maxChars = Math.max(1, Math.floor(maxTextH / lineH))
    const drawChars = chars.slice(0, maxChars)
    ctx.font = `700 ${fontSize}px "Microsoft YaHei", "PingFang SC", sans-serif`
    const totalH = (drawChars.length - 1) * lineH + fontSize
    const startY = Math.round((h - totalH) / 2 + fontSize / 2)

    ctx.textAlign = 'left'
    ctx.textBaseline = 'alphabetic'
    drawChars.forEach((ch, i) => {
      const m = ctx.measureText(ch)
      const left = m.actualBoundingBoxLeft ?? 0
      const right = m.actualBoundingBoxRight ?? m.width
      const ascent = m.actualBoundingBoxAscent ?? fontSize * 0.8
      const descent = m.actualBoundingBoxDescent ?? fontSize * 0.2
      const inkW = left + right
      const inkH = ascent + descent
      const yCenter = startY + Math.round(i * lineH)
      const x = centerX - inkW / 2 + left
      const y = yCenter + inkH / 2 - descent
      ctx.fillText(ch, x, y)
    })
    return
  }

  let fontSize = Math.min(baseSize, maxTextW)
  ctx.font = `600 ${fontSize}px "Segoe UI", "Microsoft YaHei", sans-serif`
  let draw = label
  while (fontSize > 9 && ctx.measureText(draw).width > maxTextH) {
    fontSize -= 1
    ctx.font = `600 ${fontSize}px "Segoe UI", "Microsoft YaHei", sans-serif`
  }
  while (ctx.measureText(draw).width > maxTextH && draw.length > 1) {
    draw = draw.slice(0, -1)
  }
  ctx.save()
  ctx.textAlign = 'center'
  ctx.textBaseline = 'middle'
  ctx.translate(centerX, h / 2)
  ctx.rotate(Math.PI / 2)
  ctx.fillText(draw, 0, 0)
  ctx.restore()
}

async function makeSpineBlob(_img, spineWidth, title, textLight, colors) {
  // 画布分辨率随厚度增加，厚书字更清晰更大
  const w = Math.max(40, Math.round(spineWidth * 3.2))
  const h = SPINE_H
  const canvas = document.createElement('canvas')
  canvas.width = w
  canvas.height = h
  const ctx = canvas.getContext('2d')

  const c0 = hexToRgb(colors[0])
  const c1 = hexToRgb(colors[1] || colors[0])
  const c2 = hexToRgb(colors[2] || colors[0])
  const g = ctx.createLinearGradient(0, 0, w, 0)
  g.addColorStop(0, `rgb(${c1.join(',')})`)
  g.addColorStop(0.5, `rgb(${c0.join(',')})`)
  g.addColorStop(1, `rgb(${c2.join(',')})`)
  ctx.fillStyle = g
  ctx.fillRect(0, 0, w, h)

  const shade = ctx.createLinearGradient(0, 0, w, 0)
  shade.addColorStop(0, 'rgba(255,255,255,0.12)')
  shade.addColorStop(0.18, 'rgba(255,255,255,0)')
  shade.addColorStop(0.82, 'rgba(0,0,0,0)')
  shade.addColorStop(1, 'rgba(0,0,0,0.16)')
  ctx.fillStyle = shade
  ctx.fillRect(0, 0, w, h)

  drawSpineTitle(ctx, w, h, title, textLight, spineWidth)
  return canvasToBlob(canvas)
}

/** 用已有封面图重绘书脊（修正旧导入的侧躺文字） */
export async function regenerateSpineForBook(book) {
  if (!book?.coverUrl) return book
  const img = await new Promise((resolve, reject) => {
    const el = new Image()
    el.onload = () => resolve(el)
    el.onerror = reject
    el.src = book.coverUrl
  })
  const colors = book.spineColors?.length
    ? book.spineColors
    : sampleSpineColors(img)
  const textLight =
    typeof book.textLight === 'boolean' ? book.textLight : isTextLight(colors)
  const spineBlob = await makeSpineBlob(
    img,
    book.spineWidth || 18,
    book.title || book.shortTitle || '',
    textLight,
    colors
  )
  return {
    ...book,
    spineColors: colors,
    textLight,
    spineUrl: await blobToDataUrl(spineBlob),
    spineVersion: 9
  }
}

/**
 * 将本地文件处理成书架条目（含封面/书脊 dataURL）
 */
export async function processLocalFile(file) {
  const { title, ext } = parseFileName(file)
  if (!ALLOWED_EXT.has(ext)) {
    throw new Error(`不支持的格式：.${ext || '?'}`)
  }

  let coverBlob = null
  try {
    if (ext === 'pdf') {
      coverBlob = await extractPdfCover(file)
    } else if (ext === 'epub') {
      coverBlob = await extractEpubCover(file)
    } else if (['jpg', 'jpeg', 'png', 'webp'].includes(ext)) {
      coverBlob = file
    }
  } catch {
    coverBlob = null
  }

  if (!coverBlob) {
    coverBlob = await generateTextCover(title, ext)
  }

  const normalized = await normalizeCoverBlob(coverBlob)
  const colors = sampleSpineColors(normalized.img)
  const textLight = isTextLight(colors)
  const seed = hashSeed(title + ext)
  const spineWidth = estimateSpineWidth(file.size, ext)
  const spineHeight = estimateSpineHeight(seed)
  const spineBlob = await makeSpineBlob(
    normalized.img,
    spineWidth,
    title,
    textLight,
    colors
  )

  const id = `local_${Date.now()}_${seed.toString(36).slice(-4)}`
  const coverUrl = await blobToDataUrl(normalized.blob)
  const spineUrl = await blobToDataUrl(spineBlob)

  return {
    id,
    title,
    shortTitle: shortTitle(title),
    extension: ext,
    coverUrl,
    spineUrl,
    spineColors: colors,
    spineWidth,
    spineHeight,
    textLight,
    spineVersion: 9,
    fileName: file.name,
    fileSize: file.size,
    createdAt: Date.now()
  }
}

export const IMPORT_ACCEPT =
  '.epub,.pdf,.txt,.mobi,.azw,.azw3,.fb2,.docx,.rtf,.jpg,.jpeg,.png,.webp'

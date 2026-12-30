<template>
  <Teleport to="body">
    <div
      v-if="open"
      class="reader-root"
      tabindex="0"
      ref="rootRef"
      @keydown="onKey"
    >
      <header class="reader-bar">
        <button type="button" class="bar-btn" title="返回书架" @click="close">
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path
              fill="currentColor"
              d="M15.41 7.41L14 6l-6 6 6 6 1.41-1.41L10.83 12z"
            />
          </svg>
          <span>书架</span>
        </button>
        <div class="bar-title" :title="book?.title || ''">
          {{ book?.title || '阅读' }}
        </div>
        <div class="bar-right">
          <template v-if="engine === 'pdf' || engine === 'txt'">
            <button
              v-if="engine === 'pdf'"
              type="button"
              class="bar-btn ghost"
              :class="{ on: pdfSpread }"
              title="左右双页 / 单页"
              @click="togglePdfSpread"
            >
              {{ pdfSpread ? '双页' : '单页' }}
            </button>
            <button
              type="button"
              class="bar-btn ghost"
              :disabled="page <= 1 || loading"
              @click="goPrev"
            >
              上一页
            </button>
            <span class="bar-page">{{ pdfPageLabel }}</span>
            <button
              type="button"
              class="bar-btn ghost"
              :disabled="atLastPdfSpread || loading"
              @click="goNext"
            >
              下一页
            </button>
          </template>
          <template v-else-if="engine === 'epub' || engine === 'foliate'">
            <button type="button" class="bar-btn ghost" :disabled="loading" @click="goPrev">
              上一页
            </button>
            <span v-if="engine === 'foliate' && pageCount" class="bar-page">
              {{ Math.min(100, Math.round((page / pageCount) * 100)) }}%
            </span>
            <button type="button" class="bar-btn ghost" :disabled="loading" @click="goNext">
              下一页
            </button>
          </template>
          <button
            v-if="engine === 'txt'"
            type="button"
            class="bar-btn ghost"
            title="字号"
            @click="cycleFont"
          >
            A{{ fontStep }}
          </button>
        </div>
      </header>

      <div class="reader-stage" ref="stageRef">
        <div v-if="loading" class="reader-status overlay">正在打开…</div>
        <div v-else-if="error" class="reader-status err">
          <p>{{ error }}</p>
          <button type="button" class="bar-btn" @click="close">返回</button>
        </div>

        <!-- 容器在 loading 时也要挂载，否则 ref 拿不到 -->
        <div
          v-show="engine === 'pdf' && !error"
          class="pdf-pane"
          :class="{ spread: pdfSpread }"
          ref="pdfPaneRef"
        >
          <div class="pdf-spread" :class="{ cover: pdfCoverSpread }">
            <canvas
              v-show="!pdfSpread || pdfLeftVisible"
              ref="pdfCanvasLeftRef"
              class="pdf-canvas"
              :class="{ blank: pdfCoverSpread && !pdfLeftPage }"
            />
            <canvas
              v-show="pdfSpread && pdfRightVisible"
              ref="pdfCanvasRightRef"
              class="pdf-canvas"
            />
          </div>
        </div>

        <div
          v-show="engine === 'txt' && !error"
          class="txt-pane"
          :style="txtStyle"
          v-html="txtHtml"
        />

        <div v-show="engine === 'epub' && !error" class="epub-pane" ref="epubHostRef" />

        <div v-show="engine === 'foliate' && !error" class="foliate-pane" ref="foliateHostRef" />

        <div v-show="engine === 'image' && !error" class="img-pane">
          <img v-if="imageUrl" :src="imageUrl" :alt="book?.title || ''" />
        </div>
      </div>

      <div
        v-if="
          !loading &&
          !error &&
          (engine === 'pdf' || engine === 'txt' || engine === 'epub' || engine === 'foliate')
        "
        class="tap-zones"
        aria-hidden="true"
      >
        <button type="button" class="tap-zone left" @click="goPrev" />
        <button type="button" class="tap-zone right" @click="goNext" />
      </div>
    </div>
  </Teleport>
</template>

<script setup>
import { computed, nextTick, onUnmounted, ref, watch } from 'vue'
import { getLocalFile, isReadableExt } from './localStore'

const props = defineProps({
  open: { type: Boolean, default: false },
  book: { type: Object, default: null }
})
const emit = defineEmits(['close'])

const loading = ref(false)
const error = ref('')
const engine = ref('')
const page = ref(1)
const pageCount = ref(0)
const fontStep = ref(Number(localStorage.getItem('sim-reader-font') || 2))
const txtPages = ref([])
const imageUrl = ref('')

const rootRef = ref(null)
const stageRef = ref(null)
const pdfCanvasLeftRef = ref(null)
const pdfCanvasRightRef = ref(null)
const pdfPaneRef = ref(null)
const epubHostRef = ref(null)
const foliateHostRef = ref(null)
const pdfSpread = ref(localStorage.getItem('sim-reader-pdf-spread') !== '0')
const pdfLeftVisible = ref(true)
const pdfRightVisible = ref(false)
const pdfCoverSpread = ref(false)
const pdfLeftPage = ref(0)

let pdfDoc = null
let epubBook = null
let epubRendition = null
let foliateView = null
let objectUrl = ''
let progressKey = ''
let lastFoliateCfi = ''

const FONT_SIZES = [15, 17, 19, 21, 24]

const txtStyle = computed(() => ({
  fontSize: FONT_SIZES[fontStep.value] + 'px',
  lineHeight: '1.85'
}))

/** 双页时当前对开的左右页码（封面为 封底|封面 = 2|1） */
function getPdfSpreadPages(anchor) {
  const total = pageCount.value || 1
  const a = Math.min(Math.max(1, anchor | 0), total)
  if (!pdfSpread.value) return { left: a, right: 0 }
  if (a <= 1) {
    // 封面跨页：左封底(2) 右封面(1)，铠甲才能合上
    if (total >= 2) return { left: 2, right: 1 }
    return { left: 0, right: 1 }
  }
  const left = a
  const right = a + 1
  return {
    left,
    right: right <= total ? right : 0
  }
}

const pdfPageLabel = computed(() => {
  if (engine.value !== 'pdf') {
    return `${page.value} / ${pageCount.value || '…'}`
  }
  if (!pageCount.value) return '…'
  if (!pdfSpread.value) return `${page.value} / ${pageCount.value}`
  const { left, right } = getPdfSpreadPages(page.value)
  if (page.value <= 1 && right === 1 && left === 2) {
    return `封面 / ${pageCount.value}`
  }
  if (!left && right) return `${right} / ${pageCount.value}`
  if (left && !right) return `${left} / ${pageCount.value}`
  return `${left}-${right} / ${pageCount.value}`
})

const atLastPdfSpread = computed(() => {
  if (engine.value !== 'pdf') return page.value >= pageCount.value
  if (!pageCount.value) return true
  if (!pdfSpread.value) return page.value >= pageCount.value
  if (page.value <= 1) return pageCount.value <= 2
  return page.value >= pageCount.value || page.value + 1 >= pageCount.value
})

const txtHtml = computed(() => {
  const raw = txtPages.value[page.value - 1] || ''
  return raw
    .split(/\n+/)
    .map((p) => `<p>${escapeHtml(p)}</p>`)
    .join('')
})

function escapeHtml(s) {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
}

function close() {
  saveProgress()
  emit('close')
}

function progressStorageKey(id) {
  return `sim-reader-progress:${id}`
}

function loadProgress(id) {
  try {
    return JSON.parse(localStorage.getItem(progressStorageKey(id)) || 'null')
  } catch {
    return null
  }
}

function saveProgress() {
  if (!progressKey || !props.book?.id) return
  const payload = {
    engine: engine.value,
    page: page.value,
    epubCfi: lastEpubCfi || undefined,
    foliateCfi: lastFoliateCfi || undefined,
    updatedAt: Date.now()
  }
  localStorage.setItem(progressStorageKey(props.book.id), JSON.stringify(payload))
}

let lastEpubCfi = ''

function onKey(e) {
  if (!props.open) return
  if (e.key === 'Escape') {
    e.preventDefault()
    close()
    return
  }
  if (e.key === 'ArrowLeft' || e.key === 'PageUp') {
    e.preventDefault()
    goPrev()
  } else if (e.key === 'ArrowRight' || e.key === 'PageDown' || e.key === ' ') {
    e.preventDefault()
    goNext()
  }
}

function cycleFont() {
  fontStep.value = (fontStep.value + 1) % FONT_SIZES.length
  localStorage.setItem('sim-reader-font', String(fontStep.value))
  if (engine.value === 'txt') rebuildTxtPages(lastTxtSource)
}

/**
 * 双页锚点：
 * - 1 = 封面跨页（左2封底 | 右1封面）
 * - 3,5,7… = 正文对开（3|4、5|6…）
 */
function normalizePdfPage(n) {
  const total = pageCount.value || 1
  let p = Math.min(Math.max(1, n | 0), total)
  if (!pdfSpread.value) return p
  if (p <= 2) return 1
  if (p % 2 === 0) p -= 1
  return Math.max(3, p)
}

function nextPdfAnchor(from) {
  const total = pageCount.value || 1
  if (!pdfSpread.value) return Math.min(total, from + 1)
  if (from <= 1) return total >= 3 ? 3 : 1
  const next = from + 2
  return next > total ? from : next
}

function prevPdfAnchor(from) {
  if (!pdfSpread.value) return Math.max(1, from - 1)
  if (from <= 3) return 1
  return from - 2
}

async function togglePdfSpread() {
  pdfSpread.value = !pdfSpread.value
  localStorage.setItem('sim-reader-pdf-spread', pdfSpread.value ? '1' : '0')
  page.value = normalizePdfPage(page.value)
  await nextTick()
  await renderPdfSpread(page.value)
  saveProgress()
}

async function goPrev() {
  if (engine.value === 'epub' && epubRendition) {
    await epubRendition.prev()
    return
  }
  if (engine.value === 'foliate' && foliateView) {
    await foliateView.prev()
    return
  }
  if (page.value <= 1) return
  if (engine.value === 'pdf') {
    page.value = prevPdfAnchor(page.value)
    await renderPdfSpread(page.value)
    saveProgress()
    return
  }
  page.value -= 1
  saveProgress()
}

async function goNext() {
  if (engine.value === 'epub' && epubRendition) {
    await epubRendition.next()
    return
  }
  if (engine.value === 'foliate' && foliateView) {
    await foliateView.next()
    return
  }
  if (engine.value === 'pdf') {
    if (atLastPdfSpread.value) return
    page.value = nextPdfAnchor(page.value)
    await renderPdfSpread(page.value)
    saveProgress()
    return
  }
  if (pageCount.value && page.value >= pageCount.value) return
  page.value += 1
  saveProgress()
}

async function getPdfjs() {
  const pdfjs = await import('pdfjs-dist')
  const worker = await import('pdfjs-dist/build/pdf.worker.min.mjs?url')
  pdfjs.GlobalWorkerOptions.workerSrc = worker.default
  return pdfjs
}

function getPdfViewportSize() {
  const pane = pdfPaneRef.value
  const stage = stageRef.value
  const w =
    pane?.clientWidth ||
    stage?.clientWidth ||
    Math.min(window.innerWidth, 1200)
  const h =
    pane?.clientHeight ||
    stage?.clientHeight ||
    Math.max(320, window.innerHeight - 64)
  return {
    availW: Math.max(280, w - 24),
    availH: Math.max(280, h - 16)
  }
}

async function paintPdfPage(pageNo, canvas, scale) {
  if (!pdfDoc || !canvas || pageNo < 1 || pageNo > pageCount.value) return null
  const pdfPage = await pdfDoc.getPage(pageNo)
  const viewport = pdfPage.getViewport({ scale: Math.max(0.35, scale) })
  const ctx = canvas.getContext('2d')
  const w = Math.round(viewport.width)
  const h = Math.round(viewport.height)
  canvas.width = w
  canvas.height = h
  // 用样式锁死显示尺寸，避免被 CSS 再撑破视口
  canvas.style.width = w + 'px'
  canvas.style.height = h + 'px'
  await pdfPage.render({ canvasContext: ctx, viewport }).promise
  return { w, h }
}

function clearPdfCanvas(canvas) {
  if (!canvas) return
  const ctx = canvas.getContext('2d')
  ctx?.clearRect(0, 0, canvas.width, canvas.height)
  canvas.width = 0
  canvas.height = 0
  canvas.style.width = ''
  canvas.style.height = ''
}

async function fitScaleForPages(pageNos, availW, availH, cols) {
  let maxBaseW = 1
  let maxBaseH = 1
  for (const n of pageNos) {
    if (!n || n < 1 || n > pageCount.value) continue
    const pdfPage = await pdfDoc.getPage(n)
    const base = pdfPage.getViewport({ scale: 1 })
    maxBaseW = Math.max(maxBaseW, base.width)
    maxBaseH = Math.max(maxBaseH, base.height)
  }
  const gap = cols > 1 ? 2 : 0
  const maxW = Math.max(120, (availW - gap) / cols)
  const maxH = availH
  return Math.min(2.2, maxW / maxBaseW, maxH / maxBaseH)
}

async function renderPdfSpread(anchorPage) {
  if (!pdfDoc || !pdfCanvasLeftRef.value) return
  await nextTick()
  const { availW, availH } = getPdfViewportSize()

  const anchor = normalizePdfPage(anchorPage)
  page.value = anchor

  // 单页：整页塞进视口
  if (!pdfSpread.value) {
    pdfCoverSpread.value = false
    pdfLeftPage.value = anchor
    pdfLeftVisible.value = true
    pdfRightVisible.value = false
    const scale = await fitScaleForPages([anchor], availW, availH, 1)
    await paintPdfPage(anchor, pdfCanvasLeftRef.value, scale)
    clearPdfCanvas(pdfCanvasRightRef.value)
    return
  }

  const { left: leftNo, right: rightNo } = getPdfSpreadPages(anchor)
  pdfCoverSpread.value = anchor <= 1
  pdfLeftPage.value = leftNo
  pdfLeftVisible.value = !!leftNo || (!leftNo && !!rightNo)
  pdfRightVisible.value = !!rightNo

  await nextTick()
  const scale = await fitScaleForPages(
    [leftNo, rightNo].filter(Boolean),
    availW,
    availH,
    2
  )

  if (leftNo) {
    await paintPdfPage(leftNo, pdfCanvasLeftRef.value, scale)
  } else if (rightNo && pdfCanvasLeftRef.value) {
    // 仅右页：左侧留同尺寸空白
    const painted = await paintPdfPage(rightNo, pdfCanvasRightRef.value, scale)
    const left = pdfCanvasLeftRef.value
    if (left && painted) {
      left.width = painted.w
      left.height = painted.h
      left.style.width = painted.w + 'px'
      left.style.height = painted.h + 'px'
      const ctx = left.getContext('2d')
      if (ctx) {
        ctx.fillStyle = '#f7f4ec'
        ctx.fillRect(0, 0, left.width, left.height)
      }
    }
    return
  } else {
    clearPdfCanvas(pdfCanvasLeftRef.value)
  }

  if (rightNo && pdfCanvasRightRef.value) {
    await paintPdfPage(rightNo, pdfCanvasRightRef.value, scale)
  } else {
    clearPdfCanvas(pdfCanvasRightRef.value)
  }
}

let lastTxtSource = ''

function paginateText(text, charsPerPage = 900) {
  const cleaned = String(text || '')
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .trim()
  if (!cleaned) return ['（空文件）']
  const pages = []
  let i = 0
  while (i < cleaned.length) {
    let end = Math.min(cleaned.length, i + charsPerPage)
    if (end < cleaned.length) {
      const slice = cleaned.slice(i, end)
      const breakAt = Math.max(
        slice.lastIndexOf('\n\n'),
        slice.lastIndexOf('\n'),
        slice.lastIndexOf('。'),
        slice.lastIndexOf('！'),
        slice.lastIndexOf('？'),
        slice.lastIndexOf('.')
      )
      if (breakAt > charsPerPage * 0.45) end = i + breakAt + 1
    }
    pages.push(cleaned.slice(i, end).trim())
    i = end
  }
  return pages.filter(Boolean)
}

function rebuildTxtPages(text) {
  lastTxtSource = text
  const size = FONT_SIZES[fontStep.value]
  const per = size <= 17 ? 1100 : size <= 21 ? 900 : 720
  txtPages.value = paginateText(text, per)
  pageCount.value = txtPages.value.length
  if (page.value > pageCount.value) page.value = pageCount.value || 1
}

function stripRtf(rtf) {
  return String(rtf || '')
    .replace(/\{\\.*?\}/g, ' ')
    .replace(/\\[a-z]+\d* ?/gi, ' ')
    .replace(/[{}]/g, '')
    .replace(/\s+/g, ' ')
    .trim()
}

async function decodeTextBlob(blob) {
  const buf = await blob.arrayBuffer()
  const utf8 = new TextDecoder('utf-8', { fatal: false }).decode(buf)
  if (!utf8.includes('\uFFFD')) return utf8
  try {
    return new TextDecoder('gbk').decode(buf)
  } catch {
    return utf8
  }
}

function revokeObjectUrl() {
  if (objectUrl) {
    URL.revokeObjectURL(objectUrl)
    objectUrl = ''
  }
}

async function destroyEngines() {
  saveProgress()
  if (pdfDoc) {
    try {
      await pdfDoc.destroy()
    } catch {
      /* ignore */
    }
    pdfDoc = null
  }
  if (epubRendition) {
    try {
      epubRendition.destroy()
    } catch {
      /* ignore */
    }
    epubRendition = null
  }
  if (epubBook) {
    try {
      epubBook.destroy()
    } catch {
      /* ignore */
    }
    epubBook = null
  }
  if (foliateView) {
    try {
      foliateView.close?.()
      foliateView.remove()
    } catch {
      /* ignore */
    }
    foliateView = null
  }
  revokeObjectUrl()
  imageUrl.value = ''
  txtPages.value = []
  lastEpubCfi = ''
  lastFoliateCfi = ''
}

function waitForRef(getter, tries = 30) {
  return new Promise((resolve, reject) => {
    let n = 0
    const tick = () => {
      const el = getter()
      if (el) {
        resolve(el)
        return
      }
      n += 1
      if (n >= tries) {
        reject(new Error('阅读容器未就绪'))
        return
      }
      requestAnimationFrame(tick)
    }
    tick()
  })
}

async function openBook() {
  await destroyEngines()
  loading.value = true
  error.value = ''
  engine.value = ''
  page.value = 1
  pageCount.value = 0

  const book = props.book
  if (!book?.id) {
    error.value = '未找到书籍'
    loading.value = false
    return
  }

  progressKey = progressStorageKey(book.id)
  const saved = loadProgress(book.id)
  const ext = String(book.extension || '').toLowerCase()

  try {
    const fileRow = await getLocalFile(book.id)
    if (!fileRow?.blob) {
      error.value =
        '这本书没有保存原文（可能是旧版导入）。请删除后重新「导入本地图书」，即可阅读。'
      loading.value = false
      return
    }

    const blob = fileRow.blob
    const imageExts = new Set(['jpg', 'jpeg', 'png', 'webp', 'gif'])

    if (ext === 'pdf') {
      engine.value = 'pdf'
      await nextTick()
      await waitForRef(() => pdfCanvasLeftRef.value)
      const pdfjs = await getPdfjs()
      const data = await blob.arrayBuffer()
      pdfDoc = await pdfjs.getDocument({ data }).promise
      pageCount.value = pdfDoc.numPages
      page.value = normalizePdfPage(
        Math.min(Math.max(1, saved?.page || 1), pageCount.value || 1)
      )
      await renderPdfSpread(page.value)
    } else if (ext === 'epub') {
      engine.value = 'epub'
      await nextTick()
      const host = await waitForRef(() => epubHostRef.value)
      host.innerHTML = ''
      const ePub = (await import('epubjs')).default
      const buf = await blob.arrayBuffer()
      epubBook = ePub(buf)
      epubRendition = epubBook.renderTo(host, {
        width: '100%',
        height: '100%',
        flow: 'paginated',
        allowScriptedContent: false
      })
      epubRendition.themes.default({
        body: {
          'font-family':
            '"Segoe UI", "PingFang SC", "Microsoft YaHei", serif !important',
          'line-height': '1.75 !important',
          color: '#1c1c1e !important',
          background: 'transparent !important',
          padding: '0 8% !important'
        },
        a: { color: '#3a5a8c !important' }
      })
      epubRendition.on('relocated', (loc) => {
        lastEpubCfi = loc?.start?.cfi || ''
        if (loc?.start?.displayed) {
          page.value = loc.start.displayed.page || page.value
          pageCount.value = loc.start.displayed.total || pageCount.value
        }
        saveProgress()
      })
      if (saved?.epubCfi) {
        await epubRendition.display(saved.epubCfi)
      } else {
        await epubRendition.display()
      }
    } else if (ext === 'txt' || ext === 'rtf') {
      engine.value = 'txt'
      let text = await decodeTextBlob(blob)
      if (ext === 'rtf') text = stripRtf(text)
      rebuildTxtPages(text)
      page.value = Math.min(Math.max(1, saved?.page || 1), pageCount.value || 1)
    } else if (['mobi', 'azw', 'azw3', 'fb2'].includes(ext)) {
      engine.value = 'foliate'
      await nextTick()
      const host = await waitForRef(() => foliateHostRef.value)
      host.innerHTML = ''
      await import('foliate-js/view.js')
      const view = document.createElement('foliate-view')
      view.style.cssText = 'display:block;width:100%;height:100%;'
      host.appendChild(view)
      foliateView = view
      view.addEventListener('relocate', (e) => {
        const loc = e.detail || {}
        lastFoliateCfi = loc.cfi || ''
        if (loc.location?.total) {
          page.value = Math.max(1, (loc.location.current || 0) + 1)
          pageCount.value = loc.location.total
        } else if (loc.section?.total) {
          page.value = Math.max(1, (loc.section.current || 0) + 1)
          pageCount.value = loc.section.total
        } else if (typeof loc.fraction === 'number') {
          page.value = Math.max(1, Math.round(loc.fraction * 1000))
          pageCount.value = 1000
        }
        saveProgress()
      })
      const file = new File(
        [blob],
        book.fileName || `book.${ext}`,
        { type: blob.type || 'application/octet-stream' }
      )
      await view.open(file)
      await view.init({
        lastLocation: saved?.foliateCfi || undefined,
        showTextStart: !saved?.foliateCfi
      })
    } else if (imageExts.has(ext)) {
      engine.value = 'image'
      objectUrl = URL.createObjectURL(blob)
      imageUrl.value = objectUrl
    } else if (!isReadableExt(ext)) {
      error.value = `暂不支持在线阅读 .${ext || '?'} 格式。请用 PDF / EPUB / MOBI / TXT。`
    } else {
      error.value = `暂未接入 .${ext} 阅读器`
    }
  } catch (e) {
    console.warn('open book failed', e)
    error.value = e?.message || '打开失败'
  } finally {
    loading.value = false
  }
}

let resizeTimer = 0
function onReaderResize() {
  if (!props.open || engine.value !== 'pdf' || !pdfDoc) return
  if (resizeTimer) window.clearTimeout(resizeTimer)
  resizeTimer = window.setTimeout(() => {
    renderPdfSpread(page.value)
  }, 120)
}

watch(
  () => [props.open, props.book?.id],
  async ([isOpen]) => {
    if (isOpen && props.book) {
      document.body.classList.add('sim-reader-open')
      await openBook()
      await nextTick()
      rootRef.value?.focus?.()
      // 等 loading 遮罩卸掉后再按真实视口重算一页，避免高度量不准裁切
      if (engine.value === 'pdf') {
        requestAnimationFrame(() => renderPdfSpread(page.value))
      }
      window.addEventListener('resize', onReaderResize)
    } else if (!isOpen) {
      window.removeEventListener('resize', onReaderResize)
      document.body.classList.remove('sim-reader-open')
      await destroyEngines()
      engine.value = ''
      error.value = ''
    }
  }
)

onUnmounted(() => {
  window.removeEventListener('resize', onReaderResize)
  if (resizeTimer) window.clearTimeout(resizeTimer)
  document.body.classList.remove('sim-reader-open')
  destroyEngines()
})
</script>

<style>
body.sim-reader-open {
  overflow: hidden !important;
}
</style>

<style scoped lang="scss">
.reader-root {
  position: fixed;
  inset: 0;
  z-index: 4100;
  display: flex;
  flex-direction: column;
  background:
    radial-gradient(1200px 600px at 50% -10%, #fffef8 0%, transparent 55%),
    linear-gradient(180deg, #f3f1ea 0%, #ebe7dc 100%);
  color: #1c1c1e;
  outline: none;
}

.reader-bar {
  flex: 0 0 auto;
  display: flex;
  align-items: center;
  gap: 12px;
  padding: 10px 16px;
  background: rgba(255, 255, 255, 0.72);
  backdrop-filter: blur(10px);
  border-bottom: 1px solid rgba(0, 0, 0, 0.06);
  z-index: 2;
}

.bar-title {
  flex: 1;
  min-width: 0;
  text-align: center;
  font-size: 15px;
  font-weight: 600;
  letter-spacing: 0.02em;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.bar-right {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-shrink: 0;
}

.bar-page {
  font-size: 12px;
  color: #6e6e73;
  min-width: 64px;
  text-align: center;
  font-variant-numeric: tabular-nums;
}

.bar-btn {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  border: 0;
  background: transparent;
  color: #1c1c1e;
  font-size: 13px;
  padding: 6px 10px;
  border-radius: 8px;
  cursor: pointer;

  svg {
    width: 20px;
    height: 20px;
  }

  &:hover {
    background: rgba(0, 0, 0, 0.06);
  }

  &:disabled {
    opacity: 0.35;
    cursor: default;
  }

  &.ghost {
    color: #3a3a3c;
  }

  &.on {
    background: rgba(0, 0, 0, 0.08);
    font-weight: 600;
  }
}

.reader-stage {
  flex: 1;
  min-height: 0;
  position: relative;
  display: flex;
  flex-direction: column;
  align-items: stretch;
  justify-content: stretch;
  overflow: hidden;
}

.reader-status {
  margin: auto;
  text-align: center;
  color: #6e6e73;
  font-size: 15px;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 16px;
  padding: 24px;
  z-index: 3;

  &.overlay {
    position: absolute;
    inset: 0;
    background: rgba(243, 241, 234, 0.82);
    justify-content: center;
  }

  &.err {
    color: #8b3a3a;
    max-width: 420px;
    line-height: 1.6;
  }
}

.pdf-pane {
  flex: 1 1 auto;
  min-height: 0;
  width: 100%;
  overflow: hidden;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 12px 12px 16px;
  box-sizing: border-box;
}

.pdf-spread {
  display: flex;
  flex-direction: row;
  flex-wrap: nowrap;
  align-items: center;
  justify-content: center;
  gap: 0;
  max-width: 100%;
  max-height: 100%;
}

.pdf-pane.spread .pdf-spread {
  gap: 2px;
  filter: drop-shadow(0 14px 28px rgba(40, 30, 10, 0.14));
}

.pdf-canvas {
  display: block;
  flex: 0 0 auto;
  background: #fff;
  box-shadow:
    0 1px 0 rgba(255, 255, 255, 0.7) inset,
    0 14px 28px rgba(40, 30, 10, 0.14);
  border-radius: 2px;
}

.pdf-pane.spread .pdf-canvas {
  box-shadow: none;
}

.pdf-pane.spread .pdf-canvas:first-child {
  border-radius: 2px 0 0 2px;
}

.pdf-pane.spread .pdf-canvas:last-child {
  border-radius: 0 2px 2px 0;
}

.pdf-pane.spread .pdf-spread.cover .pdf-canvas.blank {
  background: #f7f4ec;
  box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.04);
}

.txt-pane {
  flex: 1;
  overflow: auto;
  max-width: 720px;
  margin: 0 auto;
  padding: 28px 28px 64px;
  color: #1c1c1e;
  font-family: "Source Han Serif SC", "Noto Serif SC", "Songti SC", "SimSun",
    Georgia, serif;

  :deep(p) {
    margin: 0 0 0.9em;
    text-indent: 2em;
    word-break: break-word;
  }
}

.epub-pane,
.foliate-pane {
  flex: 1;
  width: 100%;
  height: 100%;
  min-height: 0;

  :deep(iframe) {
    border: 0 !important;
  }
}

.foliate-pane {
  :deep(foliate-view) {
    width: 100%;
    height: 100%;
  }
}

.img-pane {
  flex: 1;
  overflow: auto;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 24px;

  img {
    max-width: min(960px, 100%);
    max-height: calc(100vh - 120px);
    object-fit: contain;
    box-shadow: 0 16px 40px rgba(0, 0, 0, 0.18);
  }
}

.tap-zones {
  position: absolute;
  inset: 52px 0 0;
  display: flex;
  pointer-events: none;
  z-index: 1;
}

.tap-zone {
  flex: 1;
  border: 0;
  background: transparent;
  pointer-events: auto;
  cursor: pointer;

  &.left {
    max-width: 22%;
  }
  &.right {
    margin-left: auto;
    max-width: 22%;
  }
}

@media (max-width: 720px) {
  .bar-title {
    font-size: 13px;
  }
  .txt-pane {
    padding: 20px 16px 56px;
  }
}
</style>

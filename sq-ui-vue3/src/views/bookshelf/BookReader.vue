<template>
  <Teleport to="body">
    <div
      v-if="open"
      class="reader-root"
      tabindex="0"
      ref="rootRef"
      @keydown="onKey"
      @wheel="onWheel"
    >
      <div class="reader-stage" ref="stageRef">
        <div v-if="loading" class="reader-status overlay">正在打开…</div>
        <div v-else-if="error" class="reader-status err">
          <p>{{ error }}</p>
          <button type="button" class="corner-btn solid" @click="close">返回书架</button>
        </div>

        <!-- 容器在 loading 时也要挂载，否则 ref 拿不到 -->
        <div
          v-show="engine === 'pdf' && !error"
          class="pdf-pane"
          :class="{ spread: pdfSpread }"
          ref="pdfPaneRef"
        >
          <div
            class="pdf-spread"
            :class="{ cover: pdfCoverSpread }"
            ref="pdfSpreadRef"
          >
            <canvas
              v-show="!pdfSpread || pdfLeftVisible"
              ref="pdfCanvasLeftRef"
              class="pdf-canvas"
              :class="{ blank: pdfCoverSpread && !pdfLeftPage }"
            />
            <div
              v-if="pdfSpread && pdfRightVisible"
              class="book-spine"
              aria-hidden="true"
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

        <div v-show="engine === 'foliate' && !error" class="foliate-pane">
          <div class="book-spine" aria-hidden="true" />
          <div class="foliate-host" ref="foliateHostRef" />
        </div>

        <div v-show="engine === 'image' && !error" class="img-pane">
          <img v-if="imageUrl" :src="imageUrl" :alt="book?.title || ''" />
        </div>
      </div>

      <!-- 左上角：悬停显示返回 -->
      <div class="hover-zone top-left">
        <button type="button" class="corner-btn" title="返回书架（Esc）" @click="close">
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path
              fill="currentColor"
              d="M15.41 7.41L14 6l-6 6 6 6 1.41-1.41L10.83 12z"
            />
          </svg>
          <span>书架</span>
        </button>
        <button
          v-if="engine === 'pdf'"
          type="button"
          class="corner-btn"
          :class="{ on: pdfSpread }"
          title="左右双页 / 单页"
          @click="togglePdfSpread"
        >
          {{ pdfSpread ? '双页' : '单页' }}
        </button>
        <button
          v-if="engine === 'txt'"
          type="button"
          class="corner-btn"
          title="字号"
          @click="cycleFont"
        >
          A{{ fontStep }}
        </button>
      </div>

      <!-- 底部左右：悬停才显示翻页 -->
      <div
        v-if="
          !loading &&
          !error &&
          (engine === 'pdf' || engine === 'txt' || engine === 'foliate')
        "
        class="hover-zone bottom-left"
      >
        <button
          type="button"
          class="corner-btn page"
          :disabled="prevDisabled"
          title="上一页（滚轮向上）"
          @click="goPrev"
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path
              fill="currentColor"
              d="M15.41 7.41L14 6l-6 6 6 6 1.41-1.41L10.83 12z"
            />
          </svg>
          <span>上一页</span>
        </button>
      </div>
      <div
        v-if="
          !loading &&
          !error &&
          (engine === 'pdf' || engine === 'txt' || engine === 'foliate')
        "
        class="hover-zone bottom-right"
      >
        <button
          type="button"
          class="corner-btn page"
          :disabled="nextDisabled"
          title="下一页（滚轮向下）"
          @click="goNext"
        >
          <span>下一页</span>
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path
              fill="currentColor"
              d="M8.59 16.59L10 18l6-6-6-6-1.41 1.41L13.17 12z"
            />
          </svg>
        </button>
      </div>

      <div v-if="!loading && !error && pageLabelText" class="page-chip">
        {{ pageLabelText }}
      </div>

      <!-- 左缘热区：鼠标移入弹出目录 -->
      <div
        v-if="!loading && !error && tocSupported"
        class="toc-edge"
        title="目录"
        @mouseenter="openTocPanel"
      />
      <aside
        v-if="!loading && !error && tocSupported"
        class="toc-drawer"
        :class="{ open: tocOpen }"
        @mouseenter="openTocPanel"
        @mouseleave="scheduleCloseTocPanel"
      >
        <div class="toc-head">
          <strong>目录</strong>
          <span v-if="flatToc.length" class="toc-count">{{ flatToc.length }}</span>
        </div>
        <div v-if="!flatToc.length" class="toc-empty">本书暂无目录</div>
        <div v-else class="toc-list" role="tree">
          <button
            v-for="row in flatToc"
            :key="row.key"
            type="button"
            class="toc-item"
            :class="{
              active: isTocActive(row),
              muted: !canJumpToc(row)
            }"
            :style="{ paddingLeft: 14 + row.depth * 14 + 'px' }"
            :disabled="!canJumpToc(row)"
            :title="row.label"
            @click="onTocClick(row)"
          >
            {{ row.label }}
          </button>
        </div>
      </aside>
    </div>
  </Teleport>
</template>

<script setup>
import { computed, nextTick, onUnmounted, ref, watch } from 'vue'
import { fetchSimBookContent, updateSimBookProgress } from '@/api/bookshelf/book'
import { isReadableExt } from './localStore'
import { blobValidate } from '@/utils/common.js'

const props = defineProps({
  open: { type: Boolean, default: false },
  book: { type: Object, default: null }
})
const emit = defineEmits(['close', 'progress'])

const loading = ref(false)
const error = ref('')
const engine = ref('')
const page = ref(1)
const pageCount = ref(0)
const tocOpen = ref(false)
const tocItems = ref([])
const activeTocHref = ref('')
const activeTocPage = ref(0)
let tocCloseTimer = 0
const fontStep = ref(Number(localStorage.getItem('sim-reader-font') || 2))
const txtPages = ref([])
const imageUrl = ref('')

const rootRef = ref(null)
const stageRef = ref(null)
const pdfCanvasLeftRef = ref(null)
const pdfCanvasRightRef = ref(null)
const pdfPaneRef = ref(null)
const pdfSpreadRef = ref(null)
const foliateHostRef = ref(null)
const pdfSpread = ref(localStorage.getItem('sim-reader-pdf-spread') !== '0')
const pdfLeftVisible = ref(true)
const pdfRightVisible = ref(false)
const pdfCoverSpread = ref(false)
const pdfLeftPage = ref(0)

let pdfDoc = null
let foliateView = null
let objectUrl = ''
let progressKey = ''
let lastFoliateCfi = ''

const FONT_SIZES = [15, 17, 19, 21, 24]

const txtStyle = computed(() => ({
  fontSize: FONT_SIZES[fontStep.value] + 'px',
  lineHeight: '1.85'
}))

const tocSupported = computed(
  () => engine.value === 'pdf' || engine.value === 'foliate'
)

const flatToc = computed(() => {
  const out = []
  const walk = (items) => {
    if (!Array.isArray(items)) return
    for (const it of items) {
      out.push(it)
      if (it.children?.length) walk(it.children)
    }
  }
  walk(tocItems.value)
  return out
})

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

const foliatePageLabel = ref('')

const pageLabelText = computed(() => {
  if (loading.value || error.value) return ''
  if (engine.value === 'pdf' || engine.value === 'txt') return pdfPageLabel.value
  if (engine.value === 'foliate') {
    if (foliatePageLabel.value) return foliatePageLabel.value
    if (pageCount.value) return `${page.value} / ${pageCount.value}`
  }
  return ''
})

const prevDisabled = computed(() => {
  if (loading.value) return true
  if (engine.value === 'foliate') return false
  return page.value <= 1
})

const nextDisabled = computed(() => {
  if (loading.value) return true
  if (engine.value === 'foliate') return false
  return atLastPdfSpread.value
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
  saveProgress({ immediate: true, force: true, emitParent: true })
  emit('close')
}

let progressSaveTimer = 0
let lastSyncedProgressKey = ''

function progressStorageKey(id) {
  return `sim-reader-progress:${id}`
}

function loadLocalProgress(id) {
  try {
    return JSON.parse(localStorage.getItem(progressStorageKey(id)) || 'null')
  } catch {
    return null
  }
}

/** 优先服务端进度，其次本机缓存 */
function loadProgress(id, book) {
  const local = loadLocalProgress(id)
  const serverPage = book?.progressPage
  const serverCfi = book?.progressCfi
  const hasServer =
    (serverPage != null && Number(serverPage) > 0) ||
    (serverCfi && String(serverCfi).trim())
  if (!hasServer) return local
  const serverUpdated = book.progressUpdatedAt
    ? new Date(book.progressUpdatedAt).getTime()
    : 0
  const localUpdated = Number(local?.updatedAt || 0)
  // 本机更新更晚时先用本机（刚翻页未同步完），否则用服务端
  if (local && localUpdated > serverUpdated + 1000) return local
  return {
    engine: book.progressEngine || local?.engine,
    page: serverPage || local?.page || 1,
    foliateCfi: serverCfi || local?.foliateCfi || undefined,
    updatedAt: serverUpdated || localUpdated || Date.now()
  }
}

function buildProgressPayload() {
  return {
    engine: engine.value,
    page: page.value,
    foliateCfi: lastFoliateCfi || undefined,
    updatedAt: Date.now()
  }
}

function saveProgress(options = {}) {
  if (!progressKey || !props.book?.id) return
  const payload = buildProgressPayload()
  localStorage.setItem(progressStorageKey(props.book.id), JSON.stringify(payload))
  const bookId = props.book.bookId
  if (!bookId) return

  const syncKey = `${bookId}:${payload.engine}:${payload.page}:${payload.foliateCfi || ''}`
  if (syncKey === lastSyncedProgressKey && !options.force) return

  const flush = () => {
    progressSaveTimer = 0
    const latest = buildProgressPayload()
    const key = `${bookId}:${latest.engine}:${latest.page}:${latest.foliateCfi || ''}`
    if (key === lastSyncedProgressKey && !options.force) return
    lastSyncedProgressKey = key
    // 翻页中的 relocate 很密：只静默写服务端；关闭时再通知书架刷新进度展示
    if (options.emitParent) {
      emit('progress', {
        bookId,
        engine: latest.engine,
        page: latest.page,
        foliateCfi: latest.foliateCfi || '',
        updatedAt: latest.updatedAt
      })
    }
    updateSimBookProgress(bookId, {
      engine: latest.engine,
      page: latest.page,
      foliateCfi: latest.foliateCfi || ''
    }).catch((e) => {
      console.warn('sync reading progress failed', e)
      lastSyncedProgressKey = ''
    })
  }

  if (options.immediate) {
    if (progressSaveTimer) {
      window.clearTimeout(progressSaveTimer)
      progressSaveTimer = 0
    }
    flush()
    return
  }
  if (progressSaveTimer) window.clearTimeout(progressSaveTimer)
  progressSaveTimer = window.setTimeout(flush, 800)
}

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

let wheelLockUntil = 0
let wheelTurning = false
const foliateWheelDocs = new WeakSet()

/** 统一滚轮增量：兼容鼠标（line）与触控板（pixel） */
function normalizeWheelDelta(e) {
  let dy = Number(e.deltaY) || 0
  let dx = Number(e.deltaX) || 0
  // 0=pixel, 1=line, 2=page
  if (e.deltaMode === 1) {
    dy *= 24
    dx *= 24
  } else if (e.deltaMode === 2) {
    dy *= 800
    dx *= 800
  }
  // 部分鼠标驱动只给 wheelDelta
  if (!dy && !dx && typeof e.wheelDelta === 'number') {
    dy = -e.wheelDelta
  }
  return { dy, dx }
}

function openTocPanel() {
  if (tocCloseTimer) {
    window.clearTimeout(tocCloseTimer)
    tocCloseTimer = 0
  }
  tocOpen.value = true
}

function scheduleCloseTocPanel() {
  if (tocCloseTimer) window.clearTimeout(tocCloseTimer)
  tocCloseTimer = window.setTimeout(() => {
    tocOpen.value = false
    tocCloseTimer = 0
  }, 220)
}

function clearToc() {
  tocOpen.value = false
  tocItems.value = []
  activeTocHref.value = ''
  activeTocPage.value = 0
  if (tocCloseTimer) {
    window.clearTimeout(tocCloseTimer)
    tocCloseTimer = 0
  }
}

function normalizeTocTree(items, depth = 0, prefix = 'toc') {
  if (!Array.isArray(items) || !items.length) return []
  return items.map((it, i) => {
    const label = String(it.label || it.title || '未命名').trim() || '未命名'
    const children = normalizeTocTree(
      it.subitems || it.items || it.children || [],
      depth + 1,
      `${prefix}-${i}`
    )
    const pageNo = Number(it.page)
    return {
      key: `${prefix}-${i}-${label}`,
      label,
      href: it.href || null,
      page: Number.isFinite(pageNo) && pageNo > 0 ? pageNo : null,
      depth,
      children
    }
  })
}

async function resolvePdfDestToPage(dest) {
  if (!pdfDoc || dest == null) return null
  let explicit = dest
  if (typeof dest === 'string') {
    explicit = await pdfDoc.getDestination(dest)
  }
  if (!Array.isArray(explicit) || !explicit.length) return null
  const pageRef = explicit[0]
  if (typeof pageRef === 'number') return Math.max(1, pageRef + 1)
  const pageIndex = await pdfDoc.getPageIndex(pageRef)
  return Math.max(1, (pageIndex | 0) + 1)
}

async function mapPdfOutline(items, depth = 0, prefix = 'pdf') {
  if (!Array.isArray(items) || !items.length) return []
  const out = []
  for (let i = 0; i < items.length; i++) {
    const it = items[i]
    const label = String(it?.title || '未命名').trim() || '未命名'
    let pageNo = null
    try {
      pageNo = await resolvePdfDestToPage(it.dest)
    } catch {
      pageNo = null
    }
    out.push({
      key: `${prefix}-${i}-${label}`,
      label,
      href: null,
      page: pageNo,
      depth,
      children: await mapPdfOutline(it.items || [], depth + 1, `${prefix}-${i}`)
    })
  }
  return out
}

async function loadTocForEngine() {
  tocItems.value = []
  activeTocHref.value = ''
  activeTocPage.value = 0
  try {
    if (engine.value === 'foliate' && foliateView?.book?.toc) {
      tocItems.value = normalizeTocTree(foliateView.book.toc)
      return
    }
    if (engine.value === 'pdf' && pdfDoc) {
      const outline = await pdfDoc.getOutline()
      tocItems.value = await mapPdfOutline(outline || [])
    }
  } catch (e) {
    console.warn('load toc failed', e)
    tocItems.value = []
  }
}

function canJumpToc(row) {
  if (!row) return false
  if (engine.value === 'foliate') return !!row.href
  if (engine.value === 'pdf') return !!row.page
  return false
}

function isTocActive(row) {
  if (!row) return false
  if (engine.value === 'foliate') {
    return !!(row.href && activeTocHref.value && row.href === activeTocHref.value)
  }
  if (engine.value === 'pdf') {
    return !!(row.page && activeTocPage.value && row.page === activeTocPage.value)
  }
  return false
}

async function onTocClick(row) {
  if (!canJumpToc(row)) return
  try {
    if (engine.value === 'foliate' && foliateView) {
      await foliateView.goTo(row.href)
      activeTocHref.value = row.href || ''
      saveProgress()
      return
    }
    if (engine.value === 'pdf' && row.page) {
      page.value = normalizePdfPage(row.page)
      activeTocPage.value = page.value
      await renderPdfSpread(page.value)
      saveProgress()
    }
  } catch (e) {
    console.warn('toc jump failed', e)
  }
}

function isWheelOverToc(e) {
  if (tocOpen.value && typeof e.clientX === 'number' && e.clientX <= 330) {
    // 目录展开时，左侧区域优先给目录滚动
    const el =
      typeof document.elementFromPoint === 'function'
        ? document.elementFromPoint(e.clientX, e.clientY)
        : null
    if (el?.closest?.('.toc-drawer, .toc-edge')) return true
  }
  const path =
    typeof e.composedPath === 'function' ? e.composedPath() : null
  if (Array.isArray(path)) {
    return path.some(
      (n) =>
        n &&
        n.classList &&
        (n.classList.contains('toc-drawer') || n.classList.contains('toc-list'))
    )
  }
  const t = e.target
  return !!(t && typeof t.closest === 'function' && t.closest('.toc-drawer'))
}

/** 滚轮翻页：向下下一页，向上上一页（触控板防抖） */
async function onWheel(e) {
  if (!props.open || loading.value || error.value) return
  // 目录面板内保留原生滚动，不翻页、不 preventDefault
  if (isWheelOverToc(e)) return
  if (!(engine.value === 'pdf' || engine.value === 'txt' || engine.value === 'foliate')) {
    return
  }
  const { dy, dx } = normalizeWheelDelta(e)
  // 偏横向滑动时不翻页
  if (Math.abs(dx) > Math.abs(dy) && Math.abs(dx) > 12) return
  if (Math.abs(dy) < 2) return
  const now = Date.now()
  if (wheelTurning || now < wheelLockUntil) return
  // 捕获阶段也拦掉，避免 foliate/浏览器默认滚动
  if (typeof e.preventDefault === 'function') e.preventDefault()
  if (typeof e.stopPropagation === 'function') e.stopPropagation()
  wheelTurning = true
  wheelLockUntil = now + 220
  try {
    if (dy > 0) await goNext()
    else await goPrev()
  } finally {
    wheelTurning = false
  }
}

function onWindowWheel(e) {
  if (!props.open) return
  onWheel(e)
}

/** EPUB iframe 内事件出不去，必须挂到章节 document 上 */
function bindFoliateDocWheel(doc) {
  if (!doc || foliateWheelDocs.has(doc)) return
  const handler = (e) => onWheel(e)
  try {
    doc.addEventListener('wheel', handler, { capture: true, passive: false })
    foliateWheelDocs.add(doc)
  } catch (err) {
    console.warn('bind foliate wheel failed', err)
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
  if (engine.value === 'foliate' && foliateView) {
    await foliateView.prev()
    return
  }
  if (page.value <= 1) return
  if (engine.value === 'pdf') {
    page.value = prevPdfAnchor(page.value)
    activeTocPage.value = page.value
    await renderPdfSpread(page.value)
    saveProgress()
    return
  }
  page.value -= 1
  saveProgress()
}

async function goNext() {
  if (engine.value === 'foliate' && foliateView) {
    await foliateView.next()
    return
  }
  if (engine.value === 'pdf') {
    if (atLastPdfSpread.value) return
    page.value = nextPdfAnchor(page.value)
    activeTocPage.value = page.value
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

const PDF_CANVAS_MAX = 8192

function getPdfViewportSize() {
  const vv = window.visualViewport
  const pane = pdfPaneRef.value
  const pr = pane?.getBoundingClientRect?.()
  const vw = Math.floor(vv?.width || window.innerWidth)
  const vh = Math.floor(vv?.height || window.innerHeight)
  const w = Math.min(vw, Math.floor(pr?.width || vw))
  const h = Math.min(vh, Math.floor(pr?.height || vh))
  // 轻微内边距，保证整页可见又不至于缩得过小
  return {
    availW: Math.max(240, w - 4),
    availH: Math.max(240, h - 4)
  }
}

async function getPageBaseSize(pageNo) {
  const pdfPage = await pdfDoc.getPage(pageNo)
  const base = pdfPage.getViewport({
    scale: 1,
    rotation: pdfPage.rotate || 0
  })
  return { page: pdfPage, w: base.width, h: base.height, rotate: pdfPage.rotate || 0 }
}

async function paintPdfPageToSize(pageNo, canvas, cssW, cssH) {
  if (!pdfDoc || !canvas || pageNo < 1 || pageNo > pageCount.value) return null
  const pdfPage = await pdfDoc.getPage(pageNo)
  const dpr = Math.min(2, window.devicePixelRatio || 1)
  let bw = Math.max(1, Math.round(cssW * dpr))
  let bh = Math.max(1, Math.round(cssH * dpr))
  // 超大页避免 canvas 被浏览器裁切（个别扫描 PDF 尺寸异常）
  const cap = Math.max(bw / PDF_CANVAS_MAX, bh / PDF_CANVAS_MAX, 1)
  if (cap > 1) {
    bw = Math.floor(bw / cap)
    bh = Math.floor(bh / cap)
  }
  const base = pdfPage.getViewport({ scale: 1, rotation: pdfPage.rotate || 0 })
  const scale = Math.min(bw / base.width, bh / base.height)
  const viewport = pdfPage.getViewport({
    scale,
    rotation: pdfPage.rotate || 0
  })
  const ctx = canvas.getContext('2d')
  canvas.width = Math.round(viewport.width)
  canvas.height = Math.round(viewport.height)
  canvas.style.width = Math.round(cssW) + 'px'
  canvas.style.height = Math.round(cssH) + 'px'
  ctx.setTransform(1, 0, 0, 1, 0, 0)
  await pdfPage.render({ canvasContext: ctx, viewport }).promise
  return { w: Math.round(cssW), h: Math.round(cssH) }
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

function applySpreadTransform(totalW, totalH) {
  const spread = pdfSpreadRef.value
  if (!spread) return
  const { availW, availH } = getPdfViewportSize()
  const fit = Math.min(
    availW / Math.max(1, totalW),
    availH / Math.max(1, totalH),
    1
  )
  spread.style.transformOrigin = 'center center'
  // 仅当取整略超出时再收一点，保证内容完整可见
  spread.style.transform = fit < 0.998 ? `scale(${fit})` : 'none'
}

async function layoutPdfPages(pageNos) {
  const { availW, availH } = getPdfViewportSize()
  const cols = Math.max(1, pageNos.filter(Boolean).length)
  const infos = []
  for (const n of pageNos) {
    if (!n) {
      infos.push(null)
      continue
    }
    infos.push(await getPageBaseSize(n))
  }
  const valid = infos.filter(Boolean)
  const maxBaseW = Math.max(1, ...valid.map((i) => i.w))
  const maxBaseH = Math.max(1, ...valid.map((i) => i.h))
  // 等比缩放到视口内完整可见（contain）
  const scale = Math.min(
    availW / Math.max(1, maxBaseW * cols),
    availH / Math.max(1, maxBaseH)
  )
  return infos.map((info) =>
    info
      ? {
          cssW: Math.max(1, info.w * scale),
          cssH: Math.max(1, info.h * scale)
        }
      : null
  )
}

async function renderPdfSpread(anchorPage) {
  if (!pdfDoc || !pdfCanvasLeftRef.value) return
  await nextTick()

  const anchor = normalizePdfPage(anchorPage)
  page.value = anchor

  if (pdfSpreadRef.value) {
    pdfSpreadRef.value.style.transform = 'none'
    pdfSpreadRef.value.style.transformOrigin = 'center center'
  }

  // 单页
  if (!pdfSpread.value) {
    pdfCoverSpread.value = false
    pdfLeftPage.value = anchor
    pdfLeftVisible.value = true
    pdfRightVisible.value = false
    const [layout] = await layoutPdfPages([anchor])
    await paintPdfPageToSize(
      anchor,
      pdfCanvasLeftRef.value,
      layout.cssW,
      layout.cssH
    )
    clearPdfCanvas(pdfCanvasRightRef.value)
    applySpreadTransform(layout.cssW, layout.cssH)
    return
  }

  const { left: leftNo, right: rightNo } = getPdfSpreadPages(anchor)
  pdfCoverSpread.value = anchor <= 1
  pdfLeftPage.value = leftNo
  pdfLeftVisible.value = !!leftNo || (!leftNo && !!rightNo)
  pdfRightVisible.value = !!rightNo
  await nextTick()

  const sized = await layoutPdfPages([leftNo, rightNo])
  let totalW = 0
  let totalH = 0

  if (leftNo && sized[0]) {
    await paintPdfPageToSize(
      leftNo,
      pdfCanvasLeftRef.value,
      sized[0].cssW,
      sized[0].cssH
    )
    pdfCanvasLeftRef.value.style.background = '#fff'
    totalW += sized[0].cssW
    totalH = Math.max(totalH, sized[0].cssH)
  } else if (rightNo && sized[1] && pdfCanvasLeftRef.value) {
    // 仅右页：左侧同尺寸空白
    const left = pdfCanvasLeftRef.value
    clearPdfCanvas(left)
    left.style.width = sized[1].cssW + 'px'
    left.style.height = sized[1].cssH + 'px'
    left.style.background = '#f7f4ec'
    await paintPdfPageToSize(
      rightNo,
      pdfCanvasRightRef.value,
      sized[1].cssW,
      sized[1].cssH
    )
    applySpreadTransform(sized[1].cssW * 2, sized[1].cssH)
    return
  } else {
    clearPdfCanvas(pdfCanvasLeftRef.value)
  }

  if (rightNo && sized[1]) {
    await paintPdfPageToSize(
      rightNo,
      pdfCanvasRightRef.value,
      sized[1].cssW,
      sized[1].cssH
    )
    totalW += sized[1].cssW
    totalH = Math.max(totalH, sized[1].cssH)
  } else {
    clearPdfCanvas(pdfCanvasRightRef.value)
  }

  applySpreadTransform(totalW, totalH)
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
  lastFoliateCfi = ''
  foliatePageLabel.value = ''
  clearToc()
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
  if (!book?.id && !book?.bookId) {
    error.value = '未找到书籍'
    loading.value = false
    return
  }

  const progressId = book.id || String(book.bookId)
  progressKey = progressStorageKey(progressId)
  lastSyncedProgressKey = ''
  const saved = loadProgress(progressId, book)
  const ext = String(book.extension || '').toLowerCase()

  try {
    if (!book.bookId) {
      error.value = '图书未同步到服务器，请重新「导入本地图书」。'
      loading.value = false
      return
    }
    const raw = await fetchSimBookContent(book.bookId)
    if (!blobValidate(raw)) {
      let msg = '下载原文失败'
      try {
        const text = await raw.text()
        const obj = JSON.parse(text)
        if (obj?.msg) msg = obj.msg
      } catch {
        /* ignore */
      }
      throw new Error(msg)
    }
    const blob =
      raw instanceof Blob
        ? raw
        : new Blob([raw], { type: 'application/octet-stream' })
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
      activeTocPage.value = page.value
      await loadTocForEngine()
    } else if (ext === 'txt' || ext === 'rtf') {
      engine.value = 'txt'
      let text = await decodeTextBlob(blob)
      if (ext === 'rtf') text = stripRtf(text)
      rebuildTxtPages(text)
      page.value = Math.min(Math.max(1, saved?.page || 1), pageCount.value || 1)
    } else if (['epub', 'mobi', 'azw', 'azw3', 'fb2'].includes(ext)) {
      // 与 Koodo 同类思路：不用 epubjs 硬分页，改用专用分栏引擎（foliate），
      // 栏宽按容器精确计算，并覆盖掌阅书的百分比顶距，避免正文被裁切。
      engine.value = 'foliate'
      await nextTick()
      await openWithFoliate(blob, book, saved, ext)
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

/** 掌阅类 EPUB 的百分比顶距 / overflow:hidden 会在分栏里裁掉正文 */
const FOLIATE_LAYOUT_FIX_CSS = `
  .h5_mainbody, .read_main {
    overflow: visible !important;
    height: auto !important;
    max-height: none !important;
  }
  h1, h2, h3, h4, h5, h6,
  .text-title-1, .text-title-1-c, .text-title-1-ca, .text-title-1-r,
  .text-title-1-c1, .text-title-1-c2, .text-title-1-c3, .text-title-1-c00,
  .text-title-3, .text-title-3-c, .text-title-4,
  .preface-text, p.preface-text, p.preface-text-margin {
    margin-top: 0.55em !important;
    padding-top: 0 !important;
  }
  h1.text-title-1, h1.text-title-1-c, h1.text-title-1-r {
    margin: 0.35em 0 0.75em 0 !important;
  }
  .h5_mainbody > :first-child,
  .read_main > :first-child {
    margin-top: 0.15em !important;
  }
  .read_rule_tit24 .text-title-1,
  .read_rule_cover2 .preface-text,
  .read_rule_cover8 .text-title-1 {
    padding-top: 0 !important;
    margin-top: 0.35em !important;
  }
  img, svg, video {
    max-width: 100% !important;
    height: auto !important;
  }
`

function applyFoliateLayoutFix(doc) {
  if (!doc?.head) return
  if (!doc.getElementById('sim-foliate-layout-fix')) {
    const style = doc.createElement('style')
    style.id = 'sim-foliate-layout-fix'
    style.textContent = FOLIATE_LAYOUT_FIX_CSS
    doc.head.appendChild(style)
  }
  doc.querySelectorAll('[style]').forEach((el) => {
    const mt = el.style.marginTop || ''
    const pt = el.style.paddingTop || ''
    if (mt.includes('%') || (mt.endsWith('px') && parseFloat(mt) > 48)) {
      el.style.setProperty('margin-top', '0.55em', 'important')
    }
    if (pt.includes('%') || (pt.endsWith('px') && parseFloat(pt) > 48)) {
      el.style.setProperty('padding-top', '0', 'important')
    }
  })
}

/** 打开前改写章节 CSS/HTML，去掉百分比顶距（比事后注入更稳） */
function rewriteBookLayoutSource(raw) {
  if (typeof raw !== 'string' || !raw) return raw
  return raw
    .replace(/margin-top\s*:\s*\d+(\.\d+)?%/gi, 'margin-top:0.55em')
    .replace(/margin-bottom\s*:\s*\d+(\.\d+)?%/gi, 'margin-bottom:0.8em')
    .replace(/padding-top\s*:\s*\d+(\.\d+)?%/gi, 'padding-top:0')
    .replace(/padding-top\s*:\s*\d+(\.\d+)?px/gi, (m) => {
      const n = parseFloat(m.match(/[\d.]+/)?.[0] || '0')
      return n > 48 ? 'padding-top:0' : m
    })
    .replace(/margin\s*:\s*\d+(\.\d+)?%\s+/gi, 'margin:0.35em ')
    .replace(/\.h5_mainbody\s*\{\s*overflow\s*:\s*hidden/gi, '.h5_mainbody{overflow:visible')
}

async function openWithFoliate(blob, book, saved, ext) {
  const host = await waitForRef(() => foliateHostRef.value)
  host.innerHTML = ''
  await import('foliate-js/view.js')
  const view = document.createElement('foliate-view')
  view.style.cssText = 'display:block;width:100%;height:100%;'
  host.appendChild(view)
  foliateView = view

  view.addEventListener('load', (e) => {
    try {
      const doc = e.detail?.doc
      applyFoliateLayoutFix(doc)
      bindFoliateDocWheel(doc)
      // 改样式后强制重算分栏，避免仍按旧高度裁切
      view.renderer?.render?.()
    } catch (err) {
      console.warn('foliate layout fix failed', err)
    }
  })
  view.addEventListener('relocate', (e) => {
    const loc = e.detail || {}
    lastFoliateCfi = loc.cfi || ''
    activeTocHref.value = loc.tocItem?.href || activeTocHref.value || ''

    // 优先用 EPUB 自带页码表；否则用 foliate 估算位置（按字数），再退回章节进度
    if (loc.pageItem?.label) {
      const label = String(loc.pageItem.label)
      const totalHint = loc.location?.total
      page.value = Math.max(1, parseInt(label, 10) || (loc.location?.current || 0) + 1)
      pageCount.value = totalHint || pageCount.value || page.value
      foliatePageLabel.value = totalHint
        ? `${label} / ${totalHint}`
        : `第 ${label} 页`
    } else if (loc.location?.total) {
      const cur = Math.max(1, (loc.location.current || 0) + 1)
      const total = Math.max(cur, loc.location.total || 1)
      page.value = cur
      pageCount.value = total
      foliatePageLabel.value = `${cur} / ${total}`
    } else if (loc.section?.total) {
      page.value = Math.max(1, (loc.section.current || 0) + 1)
      pageCount.value = loc.section.total
      foliatePageLabel.value = `${page.value} / ${pageCount.value}`
    } else if (typeof loc.fraction === 'number') {
      page.value = Math.max(1, Math.round(loc.fraction * 1000))
      pageCount.value = 1000
      foliatePageLabel.value = `${Math.min(100, Math.round(loc.fraction * 100))}%`
    }
    saveProgress()
  })

  const file = new File([blob], book.fileName || `book.${ext}`, {
    type: blob.type || 'application/octet-stream'
  })
  await view.open(file)

  // 在首章加载前挂上源码改写（类似 Koodo 注入默认样式覆盖原书版式）
  view.book?.transformTarget?.addEventListener('data', ({ detail }) => {
    const t = detail?.type || ''
    if (
      t.includes('css') ||
      t.includes('html') ||
      t.includes('xml') ||
      t.includes('xhtml')
    ) {
      detail.data = Promise.resolve(detail.data).then(rewriteBookLayoutSource)
    }
  })

  // 缩小页边、拉满栏高，双栏铺满视口（对齐 Koodo double 模式的目标）
  const renderer = view.renderer
  if (renderer) {
    renderer.setAttribute('flow', 'paginated')
    renderer.setAttribute('margin', '16px')
    renderer.setAttribute('gap', '5%')
    renderer.setAttribute('max-column-count', '2')
    renderer.setAttribute('max-inline-size', '920px')
    renderer.setAttribute('max-block-size', '2400px')
  }

  const lastLocation = saved?.foliateCfi || undefined
  await view.init({
    lastLocation,
    showTextStart: !lastLocation
  })
  await loadTocForEngine()
}

let resizeTimer = 0
function onReaderResize() {
  if (!props.open) return
  if (resizeTimer) window.clearTimeout(resizeTimer)
  resizeTimer = window.setTimeout(() => {
    if (engine.value === 'pdf' && pdfDoc) renderPdfSpread(page.value)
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
      // capture + 非 passive：foliate 内嵌文档也能滚轮翻页
      window.addEventListener('wheel', onWindowWheel, { capture: true, passive: false })
    } else if (!isOpen) {
      window.removeEventListener('resize', onReaderResize)
      window.removeEventListener('wheel', onWindowWheel, { capture: true })
      document.body.classList.remove('sim-reader-open')
      saveProgress({ immediate: true, force: true, emitParent: true })
      await destroyEngines()
      engine.value = ''
      error.value = ''
    }
  }
)

onUnmounted(() => {
  window.removeEventListener('resize', onReaderResize)
  window.removeEventListener('wheel', onWindowWheel, { capture: true })
  if (resizeTimer) window.clearTimeout(resizeTimer)
  if (progressSaveTimer) window.clearTimeout(progressSaveTimer)
  document.body.classList.remove('sim-reader-open')
  saveProgress({ immediate: true, force: true, emitParent: true })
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
  background: #fff;
  color: #1c1c1e;
  outline: none;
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

.toc-edge {
  position: absolute;
  top: 64px;
  left: 0;
  bottom: 0;
  z-index: 8;
  width: 16px;
  cursor: pointer;
}

.toc-drawer {
  position: absolute;
  top: 0;
  left: 0;
  bottom: 0;
  z-index: 9;
  width: min(320px, 78vw);
  display: flex;
  flex-direction: column;
  background: rgba(252, 251, 248, 0.97);
  border-right: 1px solid rgba(28, 28, 30, 0.08);
  box-shadow: 8px 0 28px rgba(20, 16, 8, 0.12);
  transform: translateX(-105%);
  transition: transform 0.22s ease;
  pointer-events: none;

  &.open {
    transform: none;
    pointer-events: auto;
  }
}

.toc-head {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 18px 16px 12px;
  border-bottom: 1px solid rgba(28, 28, 30, 0.06);

  strong {
    font-size: 15px;
    font-weight: 650;
    letter-spacing: 0.02em;
  }
}

.toc-count {
  min-width: 20px;
  height: 18px;
  padding: 0 6px;
  border-radius: 9px;
  background: rgba(28, 28, 30, 0.08);
  color: #636366;
  font-size: 11px;
  line-height: 18px;
  text-align: center;
}

.toc-empty {
  padding: 24px 16px;
  color: #8e8e93;
  font-size: 13px;
}

.toc-list {
  flex: 1;
  min-height: 0;
  overflow: auto;
  padding: 8px 0 20px;
  overscroll-behavior: contain;
}

.toc-item {
  display: block;
  width: 100%;
  border: 0;
  background: transparent;
  color: #1c1c1e;
  text-align: left;
  font-size: 13px;
  line-height: 1.45;
  padding: 9px 16px 9px 14px;
  cursor: pointer;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;

  &:hover:not(:disabled) {
    background: rgba(28, 28, 30, 0.05);
  }

  &.active {
    background: rgba(28, 28, 30, 0.08);
    font-weight: 600;
  }

  &.muted,
  &:disabled {
    color: #8e8e93;
    cursor: default;
  }
}

.hover-zone {
  position: absolute;
  z-index: 5;
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 16px;
  pointer-events: auto;

  .corner-btn {
    opacity: 0;
    transform: translateY(6px);
    pointer-events: none;
    transition:
      opacity 0.18s ease,
      transform 0.18s ease,
      background 0.15s ease;
  }

  &:hover .corner-btn,
  &:focus-within .corner-btn {
    opacity: 1;
    transform: none;
    pointer-events: auto;
  }

  &.top-left {
    top: 0;
    left: 0;
    z-index: 11;
    min-width: 140px;
    min-height: 72px;
    align-items: flex-start;
  }

  &.bottom-left {
    left: 0;
    bottom: 0;
    min-width: 28%;
    min-height: 88px;
    justify-content: flex-start;
    align-items: flex-end;
  }

  &.bottom-right {
    right: 0;
    bottom: 0;
    min-width: 28%;
    min-height: 88px;
    justify-content: flex-end;
    align-items: flex-end;
  }
}

.corner-btn {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  border: 0;
  height: 40px;
  padding: 0 14px;
  border-radius: 999px;
  background: rgba(255, 255, 255, 0.88);
  color: #1c1c1e;
  font-size: 13px;
  font-weight: 600;
  cursor: pointer;
  box-shadow: 0 8px 24px rgba(40, 30, 10, 0.14);
  backdrop-filter: blur(8px);

  svg {
    width: 18px;
    height: 18px;
  }

  &:hover:not(:disabled) {
    background: #fff;
  }

  &:disabled {
    opacity: 0.35 !important;
    cursor: default;
  }

  &.on {
    background: #111;
    color: #fff;
  }

  &.solid {
    opacity: 1;
    transform: none;
    pointer-events: auto;
  }

  &.page {
    min-width: 96px;
    justify-content: center;
  }
}

.page-chip {
  position: absolute;
  left: 50%;
  bottom: 14px;
  z-index: 4;
  transform: translateX(-50%);
  padding: 5px 12px;
  border-radius: 999px;
  background: rgba(28, 28, 30, 0.52);
  color: rgba(255, 255, 255, 0.95);
  font-size: 12px;
  font-variant-numeric: tabular-nums;
  letter-spacing: 0.02em;
  pointer-events: none;
  opacity: 0.72;
  transition: opacity 0.2s ease;
}

.reader-root:hover .page-chip {
  opacity: 1;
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
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  overflow: hidden;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 0;
  box-sizing: border-box;
}

.pdf-spread {
  position: relative;
  display: flex;
  flex-direction: row;
  flex-wrap: nowrap;
  align-items: stretch;
  justify-content: center;
  gap: 0;
  margin: 0 auto;
  transform-origin: center center;
  will-change: transform;
}

.pdf-pane.spread .pdf-spread {
  gap: 0;
  box-shadow: 0 10px 28px rgba(40, 30, 10, 0.12);
}

.pdf-canvas {
  display: block;
  flex: 0 0 auto;
  background: #fff;
  box-shadow:
    0 1px 0 rgba(255, 255, 255, 0.7) inset,
    0 10px 24px rgba(40, 30, 10, 0.12);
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

.foliate-pane {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  overflow: hidden;
  background: #fff;

  .foliate-host {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
  }

  :deep(foliate-view) {
    display: block;
    width: 100%;
    height: 100%;
  }

  :deep(iframe) {
    border: 0 !important;
  }
}

/* 对开书脊：贴合中缝的细线阴影，不撑开页间距 */
.book-spine {
  position: absolute;
  top: 0;
  bottom: 0;
  left: 50%;
  z-index: 4;
  width: 28px;
  transform: translateX(-50%);
  pointer-events: none;
  background:
    linear-gradient(
      90deg,
      rgba(255, 255, 255, 0) 0%,
      rgba(120, 120, 120, 0.06) 22%,
      rgba(90, 90, 90, 0.14) 40%,
      rgba(70, 70, 70, 0.28) 48.2%,
      rgba(45, 45, 45, 0.65) 50%,
      rgba(70, 70, 70, 0.24) 51.8%,
      rgba(90, 90, 90, 0.12) 60%,
      rgba(120, 120, 120, 0.05) 78%,
      rgba(255, 255, 255, 0) 100%
    );
}

.pdf-spread > .book-spine {
  align-self: stretch;
  height: auto;
}

.foliate-pane > .book-spine {
  width: 28px;
  opacity: 0.9;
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
    max-height: calc(100vh - 48px);
    object-fit: contain;
    box-shadow: 0 16px 40px rgba(0, 0, 0, 0.18);
  }
}

@media (max-width: 720px) {
  .txt-pane {
    padding: 20px 16px 56px;
  }

  .hover-zone.bottom-left,
  .hover-zone.bottom-right {
    min-width: 42%;
  }
}
</style>

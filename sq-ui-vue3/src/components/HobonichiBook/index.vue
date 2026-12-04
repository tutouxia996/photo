<template>
  <div
    ref="stageRef"
    class="hobo-stage"
    :class="{
      closed: spread <= 0.02,
      editing: tool !== 'turn',
      turning: !!drag || animBusy,
      inspecting: !!inspectItem
    }"
    tabindex="0"
    role="img"
    :aria-label="ariaLabel"
    @keydown="onKey"
  >
    <div class="desk" aria-hidden="true" />
    <div class="vignette" aria-hidden="true" />

    <div
      ref="bookAreaRef"
      class="book-area"
      :class="{ zoomed: viewZoom > 1.01 }"
      @pointerdown.capture="onPanPointerDown"
      @auxclick.capture.prevent="onPanAuxClick"
      @wheel="onAreaWheel"
    >
      <button
        type="button"
        class="side-nav side-nav-prev"
        title="上一页"
        :disabled="!canPrev || !!inspectItem"
        @click.stop="prev"
      >‹</button>

      <div
        class="book-wrap"
        :class="{ panning: !!panDrag }"
        :style="bookWrapStyle"
      >
        <div class="book-shadow" :class="{ open: spread > 0.3 }" />
        <canvas ref="bookRef" class="book-canvas" />
        <canvas
          ref="leafRef"
          class="leaf-canvas"
          @pointerdown="onPointerDown"
          @pointermove="onPointerMove"
          @pointerup="onPointerUp"
          @pointercancel="onPointerUp"
        />
        <PageInkLayer
          :left-page-no="spreadPages.left"
          :right-page-no="spreadPages.right"
          :left-content="contentOf(spreadPages.left)"
          :right-content="contentOf(spreadPages.right)"
          :page-no="spreadInkPageNo"
          :content="spreadInkContent"
          :tool="tool"
          :color="inkColor"
          :font-family="fontFamily"
          :pen-width="penWidth"
          :brush-id="brushId"
          :rect="spreadOverlayRect"
          :preview-strokes="inkPreview"
          :interactive="inkInteractive"
          :clip-side="turningClipSide"
          :inspect-hide-id="inspectItem?.id || null"
          @update-content="onInkUpdate"
          @request-import="onRequestImport"
          @inspect-media="onInspectMedia"
          @inspect-ticket="onInspectTicket"
          @edit-ticket="onEditTicket"
          @ticket-rendered="onTicketRendered"
          @text-select="onTextSelect"
        />
      </div>

      <button
        type="button"
        class="side-nav side-nav-next"
        title="下一页"
        :disabled="!canNext || !!inspectItem"
        @click.stop="next"
      >›</button>
    </div>

    <div class="chrome">
      <div class="hint-text">
        <span>{{ hintText }}</span>
        <span class="sep">·</span>
        <span>{{ progressText }}</span>
      </div>
      <div class="key-hints" aria-label="快捷键">
        <span class="key-chip"><kbd>←</kbd><kbd>→</kbd> 翻页</span>
        <span class="key-chip"><kbd>Ctrl</kbd> + 滚轮 缩放</span>
        <span class="key-chip"><kbd>Ctrl</kbd> + <kbd>0</kbd> 复位</span>
        <span class="key-chip"><kbd>空格</kbd> / 中键 拖动画布</span>
        <span class="key-chip"><kbd>+</kbd><kbd>−</kbd> 工具栏缩放</span>
      </div>
    </div>

    <DiaryItemInspect
      v-if="inspectItem && inspectItem.kind !== 'ticket'"
      :item="inspectItem"
      :from-rect="inspectFromRect"
      @close="closeInspect"
    />
    <TicketInspect
      v-if="inspectItem?.kind === 'ticket'"
      :item="inspectItem"
      :from-rect="inspectFromRect"
      @close="closeInspect"
    />
  </div>
</template>

<script setup>
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from 'vue'
import {
  PI,
  clamp,
  createEngine,
  createUnit,
  makeCanvas,
  paintBlank,
  paintCoverBack,
  paintCoverFront,
  paintCoverInside,
  release,
  startAuto,
  stepAuto,
  stepUnit
} from './hobonichiEngine.js'
import PageInkLayer from './PageInkLayer.vue'
import DiaryItemInspect from './DiaryItemInspect.vue'
import TicketInspect from './TicketInspect.vue'
import {
  emptyContent,
  hasContent,
  pageSide,
  pageToFaceKey,
  paintLayers,
  partnerPageNo,
  spreadPageNos
} from './pageContent.js'
import { ensureDiaryFonts } from './diaryFonts.js'

const props = defineProps({
  pages: { type: Array, default: () => [] },
  coverTitle: { type: String, default: '相册日记' },
  coverSub: { type: String, default: 'HOBONICHI STYLE' },
  year: { type: [String, Number], default: () => new Date().getFullYear() },
  initialIndex: { type: Number, default: 0 },
  /** view | turn | pen | text | eraser | media | tape | ticket */
  tool: { type: String, default: 'turn' },
  inkColor: { type: String, default: '#2B2A33' },
  /** 文字工具字体 id */
  fontFamily: { type: String, default: 'default' },
  penWidth: { type: Number, default: 0.004 },
  /** 画笔预设 id */
  brushId: { type: String, default: 'pen' },
  /** Map 或普通对象：pageNo -> content */
  pageContents: { type: [Map, Object], default: () => new Map() },
  /** 视口缩放：1 / 1.25 / 1.5 / 2，不改烘焙分辨率 */
  viewZoom: { type: Number, default: 1 }
})

const emit = defineEmits([
  'change',
  'update-content',
  'need-pages',
  'request-import',
  'edit-ticket',
  'text-select',
  'update:viewZoom'
])

const stageRef = ref(null)
const bookAreaRef = ref(null)
const bookRef = ref(null)
const leafRef = ref(null)
const bookSize = ref({ w: 900, h: 650, contentW: 900, contentH: 650, padX: 0, padY: 0 })
const reducedMotion = ref(false)
const index = ref(0)
const drag = ref(null)
const coverOpen = ref(0)
const animBusy = ref(false)
/** 视口平移（放大后拖动画布） */
const pan = ref({ x: 0, y: 0 })
const panDrag = ref(null)
const spaceHeld = ref(false)
/** 当前翻页方向：true=往后翻(保留左页 HTML)，false=往前翻(保留右页) */
const turnFwd = ref(null)
const overlayRects = ref({
  left: { x: 0, y: 0, w: 0, h: 0 },
  right: { x: 0, y: 0, w: 0, h: 0 }
})
/** 查看模式：拿起的贴图 */
const inspectItem = ref(null)
const inspectFromRect = ref(null)

/**
 * 书写层矩形：优先用打开态的稳定纸面几何（不跟相机抖动），
 * 避免翻页后 pageRects 短暂错位导致点不到。
 */
const spreadOverlayRect = computed(() => {
  const { left, right } = spreadPages.value
  if (!left && !right) return { x: 0, y: 0, w: 0, h: 0 }

  const bs = bookSize.value
  const padX = bs.padX || 18
  const contentW = bs.contentW || bs.w
  const contentH = bs.contentH || bs.h
  // 与 hobonichiEngine 开本相机 cy 偏移一致：H/2 + (VH-H)*0.2 → 顶边约 (h-contentH)*0.2
  const y = Math.max(0, ((bs.h || contentH) - contentH) * 0.2)

  if (left && right) {
    return { x: padX, y, w: contentW, h: contentH }
  }
  if (right) {
    return { x: padX + contentW / 2, y, w: contentW / 2, h: contentH }
  }
  return { x: padX, y, w: contentW / 2, h: contentH }
})

/** 仅一侧可写时走单页模式 props */
const spreadInkPageNo = computed(() => {
  const { left, right } = spreadPages.value
  if (left && right) return null
  return right || left || null
})

const spreadInkContent = computed(() => {
  const n = spreadInkPageNo.value
  return n ? contentOf(n) : emptyContent()
})

/**
 * 非翻页动画中：可显示 HTML 编辑层。
 * 翻页工具静止时主要靠全量烘焙（与翻页中层级一致）；编辑工具才用 HTML 叠层。
 */
const inkPreview = computed(() => !animBusy.value && !drag.value)

/** 翻页中：只露出未翻起那半页的 HTML 美纹纸/贴图 */
const turningClipSide = computed(() => {
  if (inkPreview.value || turnFwd.value == null) return null
  const { left, right } = spreadPages.value
  if (!left || !right) return null
  return turnFwd.value ? 'left' : 'right'
})

/** 可书写：有纸页且非翻页工具（settle 中也允许，避免翻完假死） */
const inkInteractive = computed(() => {
  if (props.tool === 'turn') return false
  const { left, right } = spreadPages.value
  return !!(left || right)
})

let raf = 0
let lastTs = 0
let dpr = 1
let engine = null
let units = []
let faces = {}
let blankFront = null
let blankBack = null
let now = 0
let areaObserver = null
/** pageNo → dedicated face canvas */
const contentFaces = new Map()
/** pageNo → 上次烘焙模式：'full' | 'preview' */
const bakeMode = new Map()
/** prepareTurnBake 刚写完全量贴图，跳过 inkPreview 关闭时的重复 rebake */
let turnBakeReady = false

const leavesMeta = computed(() => {
  const sheets = props.pages || []
  const list = [{ id: 'cover', kind: 'board', role: 'cover' }]
  for (let i = 0; i < sheets.length; i += 2) {
    list.push({ id: `p-${i}`, kind: 'paper', role: 'leaf', a: sheets[i], b: sheets[i + 1] })
  }
  list.push({ id: 'back', kind: 'board', role: 'back' })
  return list
})

// 不再用 animBusy 禁用按钮——卡住时会导致彻底翻不了页
const canPrev = computed(() => index.value > 0)
const canNext = computed(() => index.value < leavesMeta.value.length)

const spread = computed(() => coverOpen.value)

const progressText = computed(() => {
  const total = Math.max(1, (props.pages || []).length)
  if (index.value === 0) return '合上'
  if (index.value >= leavesMeta.value.length) return '封底'
  const pageNo = Math.min(total, Math.max(1, (index.value - 1) * 2 + 1))
  return `${pageNo} / ${total}`
})

const viewZoom = computed(() => {
  const z = Number(props.viewZoom) || 1
  return Math.min(2.5, Math.max(1, z))
})

const bookWrapStyle = computed(() => {
  const z = viewZoom.value * (inspectItem.value ? 0.965 : 1)
  const { x, y } = pan.value
  return {
    width: `${bookSize.value.w}px`,
    height: `${bookSize.value.h}px`,
    transform: `translate(-50%, -50%) translate(${x}px, ${y}px) scale(${z})`
  }
})

const hintText = computed(() => {
  if (index.value === 0) return '拖封面右下角或按 → 打开'
  if (inspectItem.value?.kind === 'ticket') return '拖动看正反面 · 滚轮放大 · 点击空白放回'
  if (inspectItem.value) return '双击翻转背面 · 点击空白放回'
  if (props.tool === 'view') return '点击相片 / 纸条 / 物品拿起查看'
  if (props.tool === 'pen') return '在纸面上书写 · 可切换钢笔/水彩/炭笔/油画等'
  if (props.tool === 'text') return '点击放置文字'
  if (props.tool === 'media') return '拖动贴图 · 右下角缩放 · 点空白导入'
  if (props.tool === 'tape') return '拖出美纹纸 · 压住的固定 · 盖在上面的仍可拿起'
  if (props.tool === 'ticket') return '点空白放置 · 拖动位置 · 双击拿起 · 齿轮编辑'
  if (props.tool === 'eraser') return '擦除笔画、文字、贴图、美纹纸或车票'
  return '拖页角翻页'
})

const ariaLabel = computed(() => `${props.coverTitle}。${hintText.value}`)

function clampPan(x, y, zoom = viewZoom.value) {
  if (zoom <= 1.01) return { x: 0, y: 0 }
  const bw = bookSize.value.w || 1
  const bh = bookSize.value.h || 1
  // 放大后允许拖出约半个可视余量，避免画布逃出屏幕
  const maxX = Math.max(40, (bw * (zoom - 1)) / 2 + 80)
  const maxY = Math.max(40, (bh * (zoom - 1)) / 2 + 60)
  return {
    x: Math.min(maxX, Math.max(-maxX, x)),
    y: Math.min(maxY, Math.max(-maxY, y))
  }
}

function resetPan() {
  pan.value = { x: 0, y: 0 }
}

function onPanAuxClick(e) {
  // 放大时禁止中键默认「自动滚动」
  if (viewZoom.value > 1.01 && e.button === 1) e.preventDefault()
}

function onPanPointerDown(e) {
  if (viewZoom.value <= 1.01 || inspectItem.value) return
  // 中键 / Alt / 空格：拖动画布（capture，避免被书写层吃掉）
  const wantPan = e.button === 1 || e.altKey || spaceHeld.value
  if (!wantPan) return
  e.preventDefault()
  e.stopPropagation()
  panDrag.value = {
    id: e.pointerId,
    x0: e.clientX,
    y0: e.clientY,
    ox: pan.value.x,
    oy: pan.value.y
  }
  try {
    bookAreaRef.value?.setPointerCapture?.(e.pointerId)
  } catch { /* ignore */ }
  window.addEventListener('pointermove', onPanPointerMove)
  window.addEventListener('pointerup', onPanPointerUp)
  window.addEventListener('pointercancel', onPanPointerUp)
}

function onPanPointerMove(e) {
  const d = panDrag.value
  if (!d || (e.pointerId != null && e.pointerId !== d.id)) return
  pan.value = clampPan(d.ox + (e.clientX - d.x0), d.oy + (e.clientY - d.y0))
}

function onPanPointerUp(e) {
  if (panDrag.value && e?.pointerId != null && e.pointerId !== panDrag.value.id) return
  panDrag.value = null
  window.removeEventListener('pointermove', onPanPointerMove)
  window.removeEventListener('pointerup', onPanPointerUp)
  window.removeEventListener('pointercancel', onPanPointerUp)
}

function onAreaWheel(e) {
  // Ctrl+滚轮由外层日记页统一处理缩放；此处仅在放大时支持滚轮轻移
  if (e.ctrlKey || e.metaKey) return
  if (viewZoom.value <= 1.01) return
  pan.value = clampPan(pan.value.x - e.deltaX, pan.value.y - e.deltaY)
}

const spreadPages = computed(() =>
  spreadPageNos(index.value, (props.pages || []).length)
)

function contentOf(pageNo) {
  if (!pageNo) return emptyContent()
  const src = props.pageContents
  if (src instanceof Map) return src.get(pageNo) || emptyContent()
  return src?.[pageNo] || emptyContent()
}

function isBusy() {
  // settle 也算忙碌：落地后约 1s 内 leaf 仍有残影，若此时抬高 HTML 层会叠出重影/错位
  return units.some((u) => u.mode !== 'rest')
}

function syncBusy() {
  animBusy.value = isBusy()
}

function pageW() {
  return ((bookSize.value.contentW || bookSize.value.w) * dpr) / 2
}

/** 纸面贴图烘焙分辨率（约 1.25× 屏像素：够清，翻页少卡） */
function facePixelSize() {
  const screen = window.devicePixelRatio || 1
  const boost = Math.min(1.75, Math.max(screen * 1.25, screen))
  const w = Math.round(((bookSize.value.contentW || bookSize.value.w) * boost) / 2)
  const h = Math.round((bookSize.value.contentH || bookSize.value.h) * boost)
  return { w: Math.max(2, w), h: Math.max(2, h) }
}

/**
 * 翻页前把贴图/胶条烘焙进纸面。
 * @param {'next'|'prev'|'both'} [dir='both'] 只预热翻向那一侧的邻页，避免一次重绘 6 页
 */
function prepareTurnBake(dir = 'both') {
  const { left, right } = spreadPages.value
  const opts = { skipTextbox: false, skipStroke: false, skipMedia: false }
  const need = new Set()
  if (left) need.add(left)
  if (right) need.add(right)
  const idx = index.value
  const len = (props.pages || []).length
  if (dir === 'next' || dir === 'both') {
    const nextNo = spreadPageNos(idx + 1, len)
    if (nextNo.left) need.add(nextNo.left)
    if (nextNo.right) need.add(nextNo.right)
  }
  if (dir === 'prev' || dir === 'both') {
    const prevNo = spreadPageNos(Math.max(0, idx - 1), len)
    if (prevNo.left) need.add(prevNo.left)
    if (prevNo.right) need.add(prevNo.right)
  }
  need.forEach((n) => {
    if (!n || !pageHasDrawable(n)) return
    // 已是全量烘焙且尺寸未变 → 跳过，避免翻页卡顿
    if (bakeMode.get(n) === 'full') {
      const { w: W, h: H } = facePixelSize()
      const c = contentFaces.get(n)
      if (c && c.width === W && c.height === H && faces[pageToFaceKey(n)]) return
    }
    applyPageContent(n, opts)
  })
  turnBakeReady = true
}

function pageH() {
  return (bookSize.value.contentH || bookSize.value.h) * dpr
}

function syncUnits() {
  const meta = leavesMeta.value
  const prev = units
  units = meta.map((m, i) => {
    const U = createUnit(m.kind === 'board' ? 'board' : 'paper')
    const turned = i < index.value
    U.th = turned ? PI : 0
    U.goal = turned ? 1 : 0
    U.side = turned ? 1 : 0
    U.mode = 'rest'
    U.frontKey = `${m.id}-f`
    U.backKey = `${m.id}-b`
    if (prev[i] && prev[i].frontKey === U.frontKey) {
      U.th = prev[i].th
      U.om = prev[i].om
      U.de = prev[i].de
      U.tw = prev[i].tw
      U.mode = prev[i].mode
      U.goal = prev[i].goal
      U.side = prev[i].side
      U.st = prev[i].st
      U.tt = prev[i].tt
      U.fresh = prev[i].fresh
    }
    return U
  })
  buildFaces()
}

function pageHasDrawable(pageNo) {
  if (!pageNo) return false
  if (hasContent(contentOf(pageNo))) return true
  // 右页可能只靠左页上的 spread 图层
  const partner = partnerPageNo(pageNo)
  if (pageSide(pageNo) === 'right' && partner) {
    const layers = contentOf(partner).layers || []
    return layers.some((l) => l && l.space === 'spread')
  }
  return false
}

function onMediaImageReady() {
  // 贴图异步加载完成后补烘焙；用 rAF 合并连发
  if (onMediaImageReady._raf) return
  onMediaImageReady._raf = requestAnimationFrame(() => {
    onMediaImageReady._raf = 0
    rebakeVisible()
  })
}

function getContentFace(
  pageNo,
  W,
  H,
  {
    skipTextbox = false,
    skipStroke = false,
    skipInk = false,
    skipMedia = false,
    hideMediaId = null
  } = {}
) {
  const key = pageToFaceKey(pageNo)
  if (!key) return null
  let c = contentFaces.get(pageNo)
  if (!c || c.width !== W || c.height !== H) {
    c = makeCanvas(W, H)
    contentFaces.set(pageNo, c)
  }
  const side = pageSide(pageNo)
  paintBlank(c, side === 'right' ? 'right' : 'left', 11 + pageNo)
  const partner = partnerPageNo(pageNo)
  paintLayers(c, contentOf(pageNo), {
    skipTextbox,
    skipStroke,
    skipInk,
    skipMedia,
    hideMediaId,
    pageSide: side,
    extraSpreadContent: side === 'right' && partner ? contentOf(partner) : null,
    onMediaReady: onMediaImageReady
  })
  return { key, canvas: c }
}

function applyPageContent(
  pageNo,
  {
    skipTextbox = false,
    skipStroke = false,
    skipInk = false,
    skipMedia = false,
    hideMediaId = null
  } = {}
) {
  const { w: W, h: H } = facePixelSize()
  if (W < 2 || H < 2) return
  if (!pageNo || !pageHasDrawable(pageNo)) {
    const key = pageToFaceKey(pageNo)
    if (key && blankFront && blankBack) {
      faces[key] = key.endsWith('-f') ? blankFront : blankBack
      contentFaces.delete(pageNo)
      bakeMode.delete(pageNo)
      engine?.invalidateFace?.(key)
    }
    return
  }
  const face = getContentFace(pageNo, W, H, {
    skipTextbox,
    skipStroke,
    skipInk,
    skipMedia,
    hideMediaId
  })
  if (!face) return
  faces[face.key] = face.canvas
  // 仅跳过旧矢量 stroke 时仍算 full：inkRaster 已在纸面上，翻页可直接用
  bakeMode.set(
    pageNo,
    skipMedia || skipInk || skipTextbox || hideMediaId ? 'preview' : 'full'
  )
  engine?.invalidateFace?.(face.key)
  units.forEach((U) => {
    if (U.frontKey === face.key || U.backKey === face.key) U.fresh = true
  })
}

function rebakeVisible() {
  const { left, right } = spreadPages.value
  const visible = new Set([left, right].filter(Boolean))
  const preview = inkPreview.value
  const tool = props.tool
  const hideMediaId = inspectItem.value?.id || null
  const { w: W, h: H } = facePixelSize()
  for (const n of [...contentFaces.keys()]) {
    if (visible.has(n) || !pageHasDrawable(n)) continue
    const c = contentFaces.get(n)
    if (bakeMode.get(n) === 'full' && c && c.width === W && c.height === H) continue
    applyPageContent(n, { skipTextbox: false, skipStroke: false, skipMedia: false })
  }
  /**
   * 翻页工具：始终全量烘焙 → 静止层级=翻页层级，且下次拖页无需重烘（不再卡顿）。
   * 编辑工具：仅跳过当前 HTML 正在显示的那一类，避免叠影。
   * 拿起查看：从纸面烘焙里去掉该贴图，避免本上残影。
   */
  let skipTextbox = false
  let skipStroke = false
  let skipInk = false
  let skipMedia = false
  if (preview && tool !== 'turn') {
    skipTextbox = tool === 'text'
    // 画笔：旧矢量 stroke 走 HTML；inkRaster 仍烘进纸面，翻页零重绘笔迹
    skipStroke = tool === 'pen' || tool === 'eraser'
    skipInk = tool === 'eraser'
    skipMedia = tool === 'media' || tool === 'tape' || tool === 'ticket' || tool === 'view'
  }
  if (left) applyPageContent(left, { skipTextbox, skipStroke, skipInk, skipMedia, hideMediaId })
  if (right) applyPageContent(right, { skipTextbox, skipStroke, skipInk, skipMedia, hideMediaId })
}

function buildFaces() {
  const { w: W, h: H } = facePixelSize()
  const meta = leavesMeta.value
  const next = {}

  blankFront = makeCanvas(W, H)
  blankBack = makeCanvas(W, H)
  paintBlank(blankFront, 'right', 11)
  paintBlank(blankBack, 'left', 22)

  meta.forEach((m) => {
    if (m.role === 'cover') {
      const front = makeCanvas(W, H)
      const back = makeCanvas(W, H)
      paintCoverFront(front, props.coverTitle, props.coverSub, props.year)
      paintCoverInside(back, false)
      next[`${m.id}-f`] = front
      next[`${m.id}-b`] = back
    } else if (m.role === 'back') {
      const front = makeCanvas(W, H)
      const back = makeCanvas(W, H)
      paintCoverInside(front, true)
      paintCoverBack(back, props.year)
      next[`${m.id}-f`] = front
      next[`${m.id}-b`] = back
    } else {
      next[`${m.id}-f`] = blankFront
      next[`${m.id}-b`] = blankBack
    }
  })

  const coverFI = makeCanvas(W, H)
  const coverBI = makeCanvas(W, H)
  paintCoverInside(coverFI, false)
  paintCoverInside(coverBI, true)
  next.coverFI = coverFI
  next.coverBI = coverBI
  faces = next

  // 重建后把已有内容页重新 bake
  contentFaces.clear()
  bakeMode.clear()
  const src = props.pageContents
  const nos = src instanceof Map ? [...src.keys()] : Object.keys(src || {}).map(Number)
  const visible = new Set([spreadPages.value.left, spreadPages.value.right].filter(Boolean))
  const preview = inkPreview.value
  nos.forEach((n) => {
    if (pageHasDrawable(n)) {
      const onSpread = visible.has(n)
      const tool = props.tool
      applyPageContent(n, {
        skipTextbox: preview && onSpread && tool === 'text',
        skipStroke: preview && onSpread && (tool === 'pen' || tool === 'eraser'),
        skipInk: preview && onSpread && tool === 'eraser',
        skipMedia:
          preview &&
          onSpread &&
          (tool === 'media' || tool === 'tape' || tool === 'ticket' || tool === 'view')
      })
    }
  })
}

function sizeCanvases(w, h) {
  ;[bookRef.value, leafRef.value].forEach((cv) => {
    if (!cv) return
    cv.width = Math.round(w * dpr)
    cv.height = Math.round(h * dpr)
    cv.style.width = `${Math.round(w)}px`
    cv.style.height = `${Math.round(h)}px`
  })
}

function resize() {
  const el = bookAreaRef.value || stageRef.value
  if (!el || !bookRef.value || !leafRef.value) return
  dpr = Math.min(2, window.devicePixelRatio || 1)

  const MM = 96 / 25.4
  const A5_W = 148 * MM
  const A5_H = 210 * MM
  const SPREAD_W = A5_W * 2
  const SPREAD_H = A5_H

  const aw = Math.max(320, el.clientWidth - 12)
  const ah = Math.max(360, el.clientHeight - 8)
  const padX = 18
  const padY = 32
  const scale = Math.min((aw - padX * 2) / SPREAD_W, (ah - padY) / SPREAD_H, 1.2)
  const contentW = SPREAD_W * scale
  const contentH = SPREAD_H * scale

  bookSize.value = {
    w: Math.round(contentW + padX * 2),
    h: Math.round(contentH + padY),
    contentW: Math.round(contentW),
    contentH: Math.round(contentH),
    padX,
    padY
  }
  sizeCanvases(bookSize.value.w, bookSize.value.h)
  if (!engine) {
    engine = createEngine({ bookCanvas: bookRef.value, leafCanvas: leafRef.value })
  }
  buildFaces()
}

function updateOverlayRects() {
  if (!engine || !leafRef.value) return
  const W = pageW()
  const H = pageH()
  const rects = engine.pageRects(W, H)
  const cw = leafRef.value.width || 1
  const ch = leafRef.value.height || 1
  const sw = bookSize.value.w || 1
  const sh = bookSize.value.h || 1
  const sx = sw / cw
  const sy = sh / ch
  overlayRects.value = {
    left: {
      x: rects.left.x * sx,
      y: rects.left.y * sy,
      w: rects.left.w * sx,
      h: rects.left.h * sy
    },
    right: {
      x: rects.right.x * sx,
      y: rects.right.y * sy,
      w: rects.right.w * sx,
      h: rects.right.h * sy
    }
  }
}

function emitNeedPages() {
  const { left, right } = spreadPages.value
  const nos = [left, right].filter(Boolean)
  if (!nos.length) return
  emit('need-pages', {
    from: Math.min(...nos),
    to: Math.max(...nos),
    index: index.value
  })
}

function next() {
  if (!canNext.value) return
  recoverStuckInteraction(true)
  const U = units[index.value]
  if (!U || (U.mode !== 'rest' && U.mode !== 'settle' && U.mode !== 'peek')) {
    snapUnitFlat(U)
  }
  if (!U) return
  turnFwd.value = true
  prepareTurnBake('next')
  startAuto(U, true, reducedMotion.value)
}

function prev() {
  if (!canPrev.value) return
  recoverStuckInteraction(true)
  const U = units[index.value - 1]
  if (!U) return
  if (U.mode !== 'rest' && U.mode !== 'settle' && U.mode !== 'peek') {
    snapUnitFlat(U)
  }
  turnFwd.value = false
  prepareTurnBake('prev')
  startAuto(U, false, reducedMotion.value)
}

function onKey(e) {
  if (e.target && e.target.isContentEditable) return
  if (e.key === 'Escape' && inspectItem.value) {
    e.preventDefault()
    closeInspect()
    return
  }
  // 仅翻页模式响应方向键；底部 ‹ › 仍可在任意模式翻页
  if (props.tool !== 'turn' && index.value > 0) return
  if (inspectItem.value) return
  const k = e.key
  // 放大时空格留给拖动画布
  const spaceTurn = k === ' ' && viewZoom.value <= 1.01
  if (k === 'ArrowRight' || k === 'PageDown' || (spaceTurn && !e.shiftKey)) {
    e.preventDefault()
    next()
  } else if (k === 'ArrowLeft' || k === 'PageUp' || (spaceTurn && e.shiftKey)) {
    e.preventDefault()
    prev()
  }
}

function onSpaceDown(e) {
  if (e.code !== 'Space' || e.repeat) return
  if (e.target && (e.target.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName))) return
  spaceHeld.value = true
  if (viewZoom.value > 1.01) e.preventDefault()
}

function onSpaceUp(e) {
  if (e.code === 'Space') spaceHeld.value = false
}

function localPoint(e) {
  const cv = leafRef.value
  const r = cv.getBoundingClientRect()
  return {
    x: ((e.clientX - r.left) / r.width) * cv.width,
    y: ((e.clientY - r.top) / r.height) * cv.height
  }
}

function onPointerDown(e) {
  if (e.button != null && e.button !== 0) return
  if (isBusy() && !drag.value) {
    // settle/peek 残影时立刻摊平，允许马上再拖，不必干等
    const canInterrupt = units.every(
      (u) => u.mode === 'rest' || u.mode === 'settle' || u.mode === 'peek'
    )
    if (canInterrupt) settleToRest()
    else return
  }
  if (!engine) return
  // 编辑工具下，中部交给 ink 层；此处仍处理页角/封面
  const p = localPoint(e)
  const W = pageW()
  const H = pageH()
  const b = engine.toBook(p.x, p.y, W, H)
  const x = b.x
  const y = b.y
  const pos = index.value

  let leaf = -1
  let fwd = true
  // 外缘抓取阈值略放宽，避免左页回翻难点到
  const grabInner = W * 0.16
  if (x >= 0 && pos <= units.length - 1) {
    const U = units[pos]
    if (U && x > grabInner && x < W + 40) {
      leaf = pos
      fwd = true
    }
  }
  if (leaf < 0 && x < 0 && pos > 0) {
    const U = units[pos - 1]
    if (U && -x > grabInner && -x < W + 40) {
      leaf = pos - 1
      fwd = false
    }
  }
  if (leaf < 0 && pos === 0 && x >= 0 && x <= W) {
    leaf = 0
    fwd = true
  }
  if (leaf < 0) return

  // 模式隔离：非翻页工具禁止拖页（封面合上时除外，否则打不开本）
  if (props.tool !== 'turn' && pos > 0) return

  beginDrag(e, leaf, fwd, y, H)
}

function clearDragListeners() {
  window.removeEventListener('pointermove', onPointerMove)
  window.removeEventListener('pointerup', onPointerUp)
  window.removeEventListener('pointercancel', onPointerUp)
}

/** 把某页落到侧边并 rest（仅用于真正卡死时，翻页动画中途禁止调用） */
function snapUnitFlat(U) {
  if (!U) return
  const side = U.th > PI * 0.5 ? 1 : 0
  U.th = side ? PI : 0
  U.side = side
  U.goal = side
  U.om = 0
  U.de = U.tw = U.dv = U.tv = 0
  U.tt = U.th
  U.st = null
  U._auto = null
  U.mode = 'rest'
}

/** 仅清理「无主 drag」：mode=drag 但 drag.value 已空 */
function healOrphanDrag() {
  if (drag.value) return
  let healed = false
  units.forEach((U) => {
    if (U.mode === 'drag') {
      snapUnitFlat(U)
      healed = true
    }
  })
  if (healed) {
    clearDragListeners()
    syncBusy()
  }
}

/** settle 完成态收成 rest；不动 auto/free/drag（避免半页瞬翻） */
function settleToRest() {
  units.forEach((U) => {
    if (U.mode === 'settle' || U.mode === 'peek') snapUnitFlat(U)
  })
  syncBusy()
}

/** 按钮翻页前：强制打断当前交互并摊平 */
function recoverStuckInteraction(force = false) {
  if (!force) {
    healOrphanDrag()
    settleToRest()
    return
  }
  if (drag.value) {
    const U = units[drag.value.leaf]
    drag.value = null
    clearDragListeners()
    snapUnitFlat(U)
  }
  units.forEach((U) => {
    if (U.mode !== 'rest') snapUnitFlat(U)
  })
  clearDragListeners()
  syncBusy()
}

function forceRestIfFlat() {
  healOrphanDrag()
  settleToRest()
}

function beginDrag(e, leaf, fwd, y, H, { useWindow = false } = {}) {
  const U = units[leaf]
  if (!U || (U.mode !== 'rest' && U.mode !== 'settle' && U.mode !== 'peek')) return

  if (!useWindow) {
    try {
      leafRef.value.setPointerCapture?.(e.pointerId)
    } catch {
      useWindow = true
    }
  }
  // 先烘焙再进入 drag，避免预览层关掉后纸面贴图缺失/发糊
  turnFwd.value = !!fwd
  prepareTurnBake(fwd ? 'next' : 'prev')
  drag.value = {
    id: e.pointerId,
    leaf,
    fwd,
    startX: e.clientX,
    lastX: e.clientX,
    lastT: performance.now(),
    moved: false,
    tap: true,
    progress: 0,
    useWindow
  }
  U.mode = 'drag'
  U.tt = U.th
  U.st = null
  U.fresh = true
  U.vl = clamp((y != null ? y : pageH() * 0.7) / (H || pageH()), 0.15, 0.92)
  if (useWindow) {
    clearDragListeners()
    window.addEventListener('pointermove', onPointerMove)
    window.addEventListener('pointerup', onPointerUp)
    window.addEventListener('pointercancel', onPointerUp)
  }
  e.preventDefault?.()
}

function onInkUpdate({ pageNo, content }) {
  emit('update-content', { pageNo, content })
}

function onRequestImport() {
  emit('request-import')
}

function onEditTicket(payload) {
  emit('edit-ticket', payload)
}

function onTextSelect(payload) {
  emit('text-select', payload)
}

function onTicketRendered() {
  // 仅在票面离屏烘焙完成时刷新（见 ensureTicketBake → onMediaImageReady）
}

function onInspectMedia({ layer, rect }) {
  if (!layer) return
  inspectFromRect.value = rect
    ? {
        left: rect.left,
        top: rect.top,
        width: rect.width,
        height: rect.height,
        centerX: rect.centerX,
        centerY: rect.centerY
      }
    : null
  inspectItem.value = {
    id: layer._pageId || layer.id,
    kind: layer.kind || 'image',
    src: layer.src || '',
    thumbSrc: layer.thumbSrc || '',
    backSrc: layer.backSrc || '',
    fileName: layer.fileName || '',
    aspect: layer.aspect || (layer.w && layer.h ? layer.w / layer.h : 3 / 4),
    rot: layer.rot || 0,
    photoId: layer.photoId ?? null
  }
  // 立刻重烘：纸面去掉该贴图，避免拿起后本上还留影
  nextTick(() => rebakeVisible())
}

function onInspectTicket({ layer, rect }) {
  if (!layer) return
  inspectFromRect.value = rect
    ? {
        left: rect.left,
        top: rect.top,
        width: rect.width,
        height: rect.height,
        centerX: rect.centerX,
        centerY: rect.centerY
      }
    : null
  inspectItem.value = {
    id: layer._pageId || layer.id,
    kind: 'ticket',
    data: layer.data || null,
    style: layer.style || null,
    face: layer.face || 'front',
    aspect: layer.aspect || (layer.w && layer.h ? layer.w / layer.h : 876 / 539),
    rot: layer.rot || 0
  }
  nextTick(() => rebakeVisible())
}

function closeInspect() {
  inspectItem.value = null
  inspectFromRect.value = null
  nextTick(() => rebakeVisible())
}

function onPointerMove(e) {
  if (!drag.value || e.pointerId !== drag.value.id) return
  const d = drag.value
  const U = units[d.leaf]
  if (!U) return
  const t = performance.now()
  const dx = e.clientX - d.startX
  // 回翻跨度略短，减少「拖很远仍过不了中线」
  // 按视觉宽度折算，放大后拖页手感与所见一致
  const span = Math.max(120, bookSize.value.w * viewZoom.value * (d.fwd ? 0.42 : 0.36))
  let p
  if (d.fwd) p = clamp(-dx / span, 0, 1)
  else p = clamp(dx / span, 0, 1)
  d.progress = p
  if (Math.abs(dx) > 4) {
    d.moved = true
    d.tap = false
  }
  const e2 = p < 0.5 ? 2 * p * p : 1 - Math.pow(-2 * p + 2, 2) / 2
  U.tt = d.fwd ? PI * e2 : PI * (1 - e2)
  const dt = Math.max(0.008, (t - d.lastT) / 1000)
  const vx = (e.clientX - d.lastX) / dt
  // 角速度统一：向左拖 → om>0（往前翻），向右拖 → om<0（往回翻）
  // 旧逻辑回翻用了 +vx，松手时正角速度会被判成「继续往前」，差一点点就弹回
  U.om = clamp((-vx / span) * PI * 0.42, -16, 16)
  const lp = localPoint(e)
  U.vl = clamp(lp.y / pageH(), 0.15, 0.92)
  d.lastX = e.clientX
  d.lastT = t
}

function onPointerUp(e) {
  if (!drag.value || (e.pointerId != null && e.pointerId !== drag.value.id)) return
  const d = drag.value
  const U = units[d.leaf]
  drag.value = null
  clearDragListeners()
  if (!d.useWindow) {
    try {
      leafRef.value?.releasePointerCapture?.(d.id)
    } catch { /* ignore */ }
  }
  if (!U) return
  if (d.tap && !d.moved) {
    U.mode = 'rest'
    U.om = 0
    startAuto(U, d.fwd, reducedMotion.value)
    return
  }
  release(U, { fwd: d.fwd, progress: d.progress || 0 })
}

function recomputeIndex() {
  let i = 0
  while (i < units.length && units[i].th > PI * 0.5) i++
  if (i !== index.value) {
    index.value = i
    // 跨半页只更新 index，绝不打断正在进行的 drag/auto/free 动画
    emit('change', i)
    emitNeedPages()
    // 翻页动画中禁止 rebake（会卡顿）；落地后 animBusy watch 会补烘
    if (!drag.value && !isBusy()) rebakeVisible()
  }
}

function tick(ts) {
  const dt = Math.min(0.033, lastTs ? (ts - lastTs) / 1000 : 0.016)
  lastTs = ts
  now += dt

  units.forEach((U) => {
    stepAuto(U, dt)
    if (U.mode !== 'rest') stepUnit(U, dt, now, reducedMotion.value)
  })
  healOrphanDrag()
  syncBusy()
  recomputeIndex()

  if (engine) {
    const out = engine.render({
      units,
      faces,
      pageW: pageW(),
      pageH: pageH(),
      now,
      reducedMotion: reducedMotion.value,
      dpr
    })
    if (out) coverOpen.value = out.coverOpen
    updateOverlayRects()
  }

  raf = requestAnimationFrame(tick)
}

watch(leavesMeta, () => { syncUnits() })

watch(
  () => props.pageContents,
  () => {
    // 只作废当前对开，避免每次落笔清空全书 bakeMode 导致翻页又全量重烘
    const { left, right } = spreadPages.value
    if (left) bakeMode.delete(left)
    if (right) bakeMode.delete(right)
    const partnerL = left ? partnerPageNo(left) : null
    const partnerR = right ? partnerPageNo(right) : null
    if (partnerL) bakeMode.delete(partnerL)
    if (partnerR) bakeMode.delete(partnerR)
    // 落到下一帧再烘，避免松笔当帧卡死
    if (rebakeVisible._pending) return
    rebakeVisible._pending = requestAnimationFrame(() => {
      rebakeVisible._pending = 0
      rebakeVisible()
    })
  },
  { deep: true }
)

watch(
  () => props.tool,
  (tool, prev) => {
    if (tool !== 'view') closeInspect()
    // 从文字切到画笔时立刻把文字烘焙进纸面
    if (prev === 'text' && tool !== 'text') {
      nextTick(() => rebakeVisible())
    } else {
      rebakeVisible()
    }
  }
)

watch(inkPreview, (on) => {
  // 翻页开始时 prepareTurnBake 已全量烘焙；跳过重复重绘，否则会严重卡顿
  if (!on && turnBakeReady) {
    turnBakeReady = false
    return
  }
  turnBakeReady = false
  rebakeVisible()
})

watch(animBusy, (busy, was) => {
  // 翻页物理结束（进入 settle/rest）后再收尾，勿在半页时打断
  if (was && !busy) {
    turnFwd.value = null
    nextTick(() => {
      settleToRest()
      rebakeVisible()
    })
  }
})

watch(drag, (d) => {
  if (!d && !animBusy.value) turnFwd.value = null
})

watch(viewZoom, (z, prev) => {
  if (z <= 1.01) resetPan()
  else if (prev && prev > 1.01) pan.value = clampPan(pan.value.x, pan.value.y, z)
})

onMounted(() => {
  reducedMotion.value = window.matchMedia('(prefers-reduced-motion: reduce)').matches
  index.value = Math.max(0, Math.min(props.initialIndex, leavesMeta.value.length))
  syncUnits()
  resize()
  window.addEventListener('resize', resize)
  window.addEventListener('keydown', onSpaceDown)
  window.addEventListener('keyup', onSpaceUp)
  nextTick(() => {
    stageRef.value?.focus?.({ preventScroll: true })
    resize()
    emitNeedPages()
    if (bookAreaRef.value && typeof ResizeObserver !== 'undefined') {
      areaObserver = new ResizeObserver(() => resize())
      areaObserver.observe(bookAreaRef.value)
    }
  })
  ensureDiaryFonts().then((ok) => {
    if (!ok) return
    bakeMode.clear()
    rebakeVisible()
  })
  raf = requestAnimationFrame(tick)
})

onUnmounted(() => {
  cancelAnimationFrame(raf)
  window.removeEventListener('resize', resize)
  window.removeEventListener('keydown', onSpaceDown)
  window.removeEventListener('keyup', onSpaceUp)
  onPanPointerUp({})
  areaObserver?.disconnect()
  areaObserver = null
  engine = null
  contentFaces.clear()
  bakeMode.clear()
})

defineExpose({ next, prev, index, spreadPages, rebakeVisible })
</script>

<style scoped lang="scss">
.hobo-stage {
  position: relative;
  width: 100%;
  height: 100%;
  min-height: 0;
  display: flex;
  flex-direction: column;
  overflow: hidden;
  outline: none;
  user-select: none;
  touch-action: none;
  background: #ebe6dc;
  color: #3e3426;
}

.desk {
  position: absolute;
  inset: 0;
  background:
    radial-gradient(ellipse at 50% 42%, rgba(255, 250, 240, 0.9), transparent 58%),
    linear-gradient(180deg, #f0ebe1 0%, #ebe6dc 42%, #e3ddd2 100%);
  pointer-events: none;
}

.vignette {
  position: absolute;
  inset: 0;
  pointer-events: none;
  background: radial-gradient(ellipse at 50% 50%, transparent 58%, rgba(120, 104, 80, 0.07) 100%);
}

.book-area {
  position: relative;
  z-index: 1;
  flex: 1;
  min-height: 0;
  overflow: hidden;
  &.zoomed {
    cursor: grab;
  }
  &.zoomed:has(.book-wrap.panning) {
    cursor: grabbing;
  }
}

.side-nav {
  position: absolute;
  top: 50%;
  z-index: 10;
  transform: translateY(-50%);
  width: 40px;
  height: 40px;
  border-radius: 50%;
  border: 1px solid rgba(62, 52, 38, 0.16);
  /* 不透明底，避免 backdrop-filter 把底下胶条/贴图糊掉 */
  background: #fffaf2;
  color: rgba(62, 52, 38, 0.72);
  font-size: 22px;
  line-height: 1;
  cursor: pointer;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  pointer-events: auto;
  box-shadow: 0 2px 10px rgba(70, 56, 36, 0.08);
  &:hover:not(:disabled) {
    background: #fffdf8;
    color: #2b2a33;
  }
  &:disabled {
    opacity: 0.28;
    cursor: default;
  }
}

.side-nav-prev {
  left: 10px;
}

.side-nav-next {
  right: 10px;
}

@media (max-width: 768px) {
  .side-nav {
    width: 36px;
    height: 36px;
    font-size: 20px;
  }
  .side-nav-prev { left: 4px; }
  .side-nav-next { right: 4px; }
}

.book-wrap {
  position: absolute;
  left: 50%;
  top: 50%;
  transform: translate(-50%, -50%);
  transform-origin: center center;
  will-change: transform;
  transition: filter 0.45s ease;
  &.panning {
    transition: none;
  }
  &::before {
    content: '';
    display: block;
    width: 100%;
    height: 100%;
  }
}

/* 拿起物品时：日记本退后、略虚（缩放在 inline style 里乘 0.965） */
.hobo-stage.inspecting .book-wrap {
  filter: blur(2.4px) brightness(0.78) saturate(0.88);
  pointer-events: none;
}

.hobo-stage.inspecting .side-nav,
.hobo-stage.inspecting .chrome {
  opacity: 0.35;
  transition: opacity 0.35s ease;
}

.book-shadow {
  position: absolute;
  left: 50%;
  right: 2%;
  bottom: 0;
  height: 18%;
  background: radial-gradient(ellipse at 50% 30%, rgba(70, 56, 36, 0.34), transparent 70%);
  filter: blur(12px);
  pointer-events: none;
  z-index: 0;
  opacity: 0.9;
  transition: left 0.55s cubic-bezier(.22,.61,.24,1), right 0.55s cubic-bezier(.22,.61,.24,1), opacity 0.3s;
  &.open {
    left: 2%;
    right: 2%;
    opacity: 1;
  }
}

.book-canvas,
.leaf-canvas {
  position: absolute;
  inset: 0;
  display: block;
  width: 100%;
  height: 100%;
  touch-action: none;
}

.book-canvas {
  z-index: 1;
  pointer-events: none;
}

.leaf-canvas {
  z-index: 2;
  cursor: grab;
  &:active { cursor: grabbing; }
}

/* 翻页模式：leaf 必须在最上面可拖 */
.hobo-stage:not(.editing) .leaf-canvas {
  z-index: 8;
  pointer-events: auto !important;
  cursor: grab;
}
/* 静止：清晰层盖在书页上（不接手势） */
.hobo-stage:not(.editing):not(.turning) .ink-layer {
  z-index: 9 !important;
  pointer-events: none !important;
}
/* 翻页中：压在 leaf 之下、书页之上——未翻起的半页继续显示清晰 HTML 美纹纸 */
.hobo-stage:not(.editing).turning .ink-layer {
  z-index: 3 !important;
  pointer-events: none !important;
}

.hobo-stage.editing .leaf-canvas {
  /* 非翻页模式：翻页层不接手势，避免与书写/贴图抢操作 */
  pointer-events: none !important;
  z-index: 2;
  cursor: default;
}

/* 合上时即使在编辑工具，也要能拖开封面 */
.hobo-stage.editing.closed .leaf-canvas {
  pointer-events: auto !important;
  z-index: 8;
  cursor: grab;
}

.chrome {
  position: relative;
  z-index: 2;
  flex: none;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 6px;
  padding: 6px 12px calc(10px + env(safe-area-inset-bottom));
  pointer-events: none;
}

.hint-text {
  font-family: 'Jost', 'Zen Kaku Gothic New', sans-serif;
  font-size: 13px;
  letter-spacing: 0.06em;
  color: rgba(62, 52, 38, 0.52);
  .sep { margin: 0 8px; opacity: 0.4; }
}

.key-hints {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: center;
  gap: 8px 12px;
  max-width: min(920px, 96vw);
}

.key-chip {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  font-family: 'Jost', 'Zen Kaku Gothic New', 'Noto Sans SC', sans-serif;
  font-size: 11px;
  letter-spacing: 0.04em;
  color: rgba(62, 52, 38, 0.42);
  white-space: nowrap;

  kbd {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    min-width: 1.35em;
    padding: 1px 5px;
    border-radius: 4px;
    border: 1px solid rgba(62, 52, 38, 0.14);
    background: rgba(255, 252, 245, 0.72);
    box-shadow: 0 1px 0 rgba(62, 52, 38, 0.08);
    color: rgba(62, 52, 38, 0.62);
    font-family: inherit;
    font-size: 10px;
    line-height: 1.35;
  }
}

@media (max-width: 720px) {
  .key-hints {
    gap: 6px 8px;
  }
  .key-chip {
    font-size: 10px;
  }
}
</style>

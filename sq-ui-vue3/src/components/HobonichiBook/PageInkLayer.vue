<template>
  <div
    class="ink-layer"
    :class="[`tool-${tool}`, { active: enabled, spread: isSpread }]"
    :style="wrapStyle"
  >
    <!-- WebGL 笔迹层：书写/橡皮时显示；翻页走 inkRaster 烘焙贴图 -->
    <canvas
      ref="glRef"
      class="ink-gl"
      :class="{ active: tool === 'eraser' || glDrawing || glErasing }"
    />
    <canvas
      ref="drawRef"
      class="ink-draw"
      @pointerdown="onDrawDown"
      @pointermove="onDrawMove"
      @pointerup="onDrawUp"
      @pointercancel="onDrawUp"
    />

    <div
      v-for="box in textboxes"
      v-show="tool === 'text'"
      :key="box.id"
      class="text-box"
      :class="{ selected: selectedId === box.id }"
      :style="boxStyle(box)"
      @pointerdown.stop="onBoxPointerDown($event, box)"
    >
      <div class="text-handle" title="拖动" @pointerdown.stop="onDragStart($event, box)" />
      <div
        class="text-body"
        :class="{ 'diary-font-jing': isJingFont(box) }"
        contenteditable="true"
        spellcheck="false"
        :data-id="box.id"
        :style="textBodyStyle(box)"
        @focus="onTextFocus(box)"
        @blur="onTextBlur($event, box)"
        @keydown.stop
      >{{ box.text }}</div>
      <div
        class="text-resize"
        title="缩放"
        @pointerdown.stop="onTextResizeStart($event, box)"
      />
    </div>

    <!-- 贴图与美纹纸按图层顺序统一叠放，后加的盖住先加的（含胶条） -->
    <template v-for="(item, idx) in overlayStack" :key="item.id">
      <div
        v-if="item.type === 'media'"
        v-show="showMediaOverlay"
        class="media-box"
        :class="{
          selected: selectedId === item.id,
          editable: tool === 'media' && !isPinned(item),
          inspectable: tool === 'view' && !isPinned(item),
          erasable: tool === 'eraser',
          pinned: isPinned(item),
          lifted: isInspectHidden(item),
          video: item.kind === 'video',
          sketch: item.kind === 'sketch'
        }"
        :style="mediaStyle(item, idx)"
        :title="isPinned(item) ? '已用美纹纸固定，不可移动或拿起' : undefined"
        @pointerdown.stop="onMediaPointerDown($event, item)"
        @dblclick.prevent.stop="onMediaDblClick($event, item)"
      >
        <!-- 简笔画贴纸：透明 PNG，不套胶片框 -->
        <template v-if="item.kind === 'sketch'">
          <img
            v-if="mediaThumbSrc(item) && !isMediaReady(item)"
            class="media-el media-el--thumb media-sketch-preview"
            :src="mediaThumbSrc(item)"
            alt=""
            draggable="false"
            decoding="async"
          />
          <img
            class="media-el media-el--full media-sketch is-hires"
            :class="{ ready: isMediaReady(item) }"
            :src="mediaSrc(item)"
            :alt="item.fileName || ''"
            draggable="false"
            decoding="async"
            @load="onMediaFullLoad($event, item)"
            @dblclick.prevent.stop="onMediaDblClick($event, item)"
          />
        </template>
        <FilmFrame
          v-else
          class="media-film"
          :photo="filmPhotoOf(item)"
          mode="thumb"
          :live="item.kind === 'video'"
          :show-border="true"
          :show-info="false"
          :stock-id="filmStockId"
          :frame-no="filmFrameNo(item)"
          :max-long-edge="1600"
        >
          <video
            v-if="item.kind === 'video'"
            class="media-el media-image"
            :src="mediaSrc(item)"
            :poster="mediaPoster(item)"
            controls
            playsinline
            preload="metadata"
            controlslist="nofullscreen noremoteplayback"
            disablepictureinpicture
            @pointerdown.stop="onVideoPointerDown($event, item)"
            @dblclick.prevent.stop="onMediaDblClick($event, item)"
          />
          <template v-else>
            <img
              v-if="mediaThumbSrc(item) && !isMediaReady(item)"
              class="media-el media-el--thumb media-image-preview"
              :src="mediaThumbSrc(item)"
              alt=""
              draggable="false"
              decoding="async"
            />
            <img
              class="media-el media-el--full media-image is-hires"
              :class="{ ready: isMediaReady(item) }"
              :src="mediaSrc(item)"
              :alt="item.fileName || ''"
              draggable="false"
              decoding="async"
              @load="onMediaFullLoad($event, item)"
              @dblclick.prevent.stop="onMediaDblClick($event, item)"
            />
          </template>
        </FilmFrame>
        <template v-if="tool === 'media' && !isPinned(item)">
          <div class="media-handle" title="拖动" @pointerdown.stop="onMediaDragStart($event, item)" />
          <div class="media-resize" title="缩放" @pointerdown.stop="onMediaResizeStart($event, item)" />
        </template>
      </div>

      <div
        v-else-if="item.type === 'ticket'"
        v-show="showMediaOverlay"
        class="ticket-box"
        :class="{
          selected: selectedId === item.id,
          editable: tool === 'ticket' && !isPinned(item),
          inspectable: (tool === 'view' || tool === 'ticket') && !isPinned(item),
          erasable: tool === 'eraser',
          pinned: isPinned(item),
          lifted: isInspectHidden(item)
        }"
        :style="ticketStyle(item, idx)"
        :title="
          isPinned(item)
            ? '已用美纹纸固定，不可移动'
            : tool === 'ticket'
              ? '拖动移动 · 双击拿起 · 点齿轮编辑'
              : '双击拿起车票'
        "
        @pointerdown.stop="onTicketPointerDown($event, item)"
        @dblclick.prevent.stop="onTicketDblClick($event, item)"
      >
        <TrainTicketCard
          class="ticket-card"
          :data="item.data"
          :style-config="item.style"
          :face="item.face || 'front'"
          :width-px="ticketWidthPx(item)"
        />
        <template v-if="tool === 'ticket' && !isPinned(item)">
          <div class="ticket-handle" title="拖动" @pointerdown.stop="onTicketDragStart($event, item)" />
          <button
            type="button"
            class="ticket-gear"
            title="票面设置"
            aria-label="票面设置"
            @pointerdown.stop
            @click.stop="onTicketGearClick($event, item)"
          >
            <svg viewBox="0 0 24 24" width="14" height="14" aria-hidden="true">
              <path
                fill="currentColor"
                d="M19.14 12.94c.04-.31.06-.63.06-.94s-.02-.63-.06-.94l2.03-1.58a.5.5 0 0 0 .12-.64l-1.92-3.32a.5.5 0 0 0-.6-.22l-2.39.96a7.07 7.07 0 0 0-1.63-.94l-.36-2.54a.5.5 0 0 0-.5-.42h-3.84a.5.5 0 0 0-.5.42l-.36 2.54c-.59.22-1.14.53-1.63.94l-2.39-.96a.5.5 0 0 0-.6.22L2.71 8.84a.5.5 0 0 0 .12.64l2.03 1.58c-.04.31-.06.63-.06.94s.02.63.06.94L2.83 14.52a.5.5 0 0 0-.12.64l1.92 3.32c.14.24.43.34.69.22l2.39-.96c.5.41 1.05.73 1.63.94l.36 2.54c.05.24.26.42.5.42h3.84c.24 0 .45-.18.5-.42l.36-2.54c.59-.22 1.14-.53 1.63-.94l2.39.96c.26.12.55.02.69-.22l1.92-3.32a.5.5 0 0 0-.12-.64l-2.03-1.58zM12 15.5A3.5 3.5 0 1 1 12 8.5a3.5 3.5 0 0 1 0 7z"
              />
            </svg>
          </button>
        </template>
      </div>

      <div
        v-else-if="item.type === 'tape'"
        v-show="showMediaOverlay"
        class="tape-layer"
        :class="{
          selected: selectedId === item.id,
          editable: tool === 'tape',
          interactive: tool === 'tape' || tool === 'eraser'
        }"
        :style="tapeStyle(item, idx)"
        @pointerdown.stop="onTapePointerDown($event, item)"
      >
        <div class="masking-tape-body" :style="tapeBodyStyle(item)" />
        <template v-if="tool === 'tape'">
          <div class="tape-move" title="拖动位置" @pointerdown.stop="onTapeDragStart($event, item)" />
          <div class="tape-len a" title="调整长度" @pointerdown.stop="onTapeLenStart($event, item, 'a')" />
          <div class="tape-len b" title="调整长度" @pointerdown.stop="onTapeLenStart($event, item, 'b')" />
        </template>
      </div>
    </template>

    <div
      v-if="draftingTape"
      class="tape-layer drafting"
      :style="tapeStyle(draftingTape, overlayStack.length + 2)"
    >
      <div class="masking-tape-body" :style="tapeBodyStyle(draftingTape)" />
    </div>
  </div>
</template>

<script setup>
import { computed, nextTick, onMounted, onUnmounted, ref, watch } from 'vue'
import FilmFrame from '@/components/FilmFrame/index.vue'
import TrainTicketCard from './TrainTicketCard.vue'
import {
  buildOverlayStack,
  clampMediaRect,
  filmFrameNo,
  hitTestMedia,
  hitTestStroke,
  hitTestTape,
  hitTestTextbox,
  hitTestTicket,
  isLayerPinned,
  mediaHeightForWidth,
  mergeSpreadLayers,
  newId,
  paintStrokeOnCtx,
  readAlbumFilmStockId,
  resolveMediaUrl,
  resolveTextFontCss,
  simplifyStroke,
  tapePinsLayer
} from './pageContent.js'
import { densifyStrokePoints, getBrushPreset } from './brushPresets.js'
import { findInkRaster, loadInkImage, upsertInkRaster, warmInkCache } from './inkRaster.js'
import { WebGLBrushEngine } from './webglBrushEngine.js'
import { JING_FONT_ID, ensureDiaryFonts } from './diaryFonts.js'
import {
  clampTapePosition,
  createTapeClip,
  defaultTapeThick,
  maskingTapeUrl,
  tapeFromDrag
} from './maskingTape.js'
import {
  createTicketLayer,
  defaultTicketSize,
  ensureTicketBake,
  normalizeStyleConfig,
  normalizeTicketData,
  TICKET_ASPECT
} from './trainTicket.js'

const filmStockId = ref(readAlbumFilmStockId())

function syncFilmStock() {
  filmStockId.value = readAlbumFilmStockId()
}

function filmPhotoOf(m) {
  return {
    photoId: m?.photoId,
    fileName: m?.fileName,
    shootTime: m?.shootTime || null,
    location: m?.location || null
  }
}

const props = defineProps({
  pageNo: { type: Number, default: null },
  content: { type: Object, default: null },
  leftPageNo: { type: Number, default: null },
  rightPageNo: { type: Number, default: null },
  leftContent: { type: Object, default: null },
  rightContent: { type: Object, default: null },
  tool: { type: String, default: 'turn' },
  color: { type: String, default: '#2B2A33' },
  /** 新建文字框字体 id，见 DIARY_TEXT_FONTS */
  fontFamily: { type: String, default: 'default' },
  penWidth: { type: Number, default: 0.004 },
  /** 画笔预设 id，见 brushPresets.js */
  brushId: { type: String, default: 'pen' },
  rect: { type: Object, default: () => ({ x: 0, y: 0, w: 0, h: 0 }) },
  /** 对开外缘可拖翻的宽度（相对整幅）；略加大便于回翻 */
  previewStrokes: { type: Boolean, default: true },
  interactive: { type: Boolean, default: true },
  /** 查看模式拿起中：隐藏页上对应贴图，留下「被拿起」空位 */
  inspectHideId: { type: String, default: null },
  /** 翻页中只保留静止半页的 HTML 层：'left' | 'right' | null */
  clipSide: { type: String, default: null }
})

const emit = defineEmits([
  'update-content',
  'request-import',
  'inspect-media',
  'inspect-ticket',
  'edit-ticket',
  'ticket-rendered',
  'text-select'
])

const drawRef = ref(null)
const glRef = ref(null)
/** @type {import('vue').Ref<InstanceType<typeof WebGLBrushEngine>|null>} */
const glEngine = ref(null)
const glDrawing = ref(false)
const glErasing = ref(false)
const selectedId = ref(null)
const drafting = ref(null)
const draftingTape = ref(null)
const dragging = ref(null)
const resizing = ref(null)
/** 车票拖动时仅改本地坐标，松手再写回，避免每帧重渲票面 */
const ticketDragLive = ref(null)
/** 橡皮滑动擦除中 */
const erasing = ref(null)
/** 已加载清晰大图的贴图 id（blur-up） */
const mediaReadyIds = ref(new Set())

const isSpread = computed(() => !!(props.leftPageNo && props.rightPageNo))

/** 对开图层挂在左页；仅右页时挂右页 */
const hostPageNo = computed(() => {
  if (isSpread.value) return props.leftPageNo
  return props.pageNo || props.rightPageNo || props.leftPageNo
})

const hostContent = computed(() => {
  if (isSpread.value) return props.leftContent
  return props.content || props.rightContent || props.leftContent
})

const enabled = computed(() =>
  props.interactive &&
  (isSpread.value || !!props.pageNo || !!props.leftPageNo || !!props.rightPageNo)
)

const wrapStyle = computed(() => {
  const style = {
    left: `${props.rect.x || 0}px`,
    top: `${props.rect.y || 0}px`,
    width: `${Math.max(0, props.rect.w || 0)}px`,
    height: `${Math.max(0, props.rect.h || 0)}px`,
    pointerEvents: enabled.value ? 'auto' : 'none',
    zIndex: enabled.value ? 6 : 0
  }
  // 翻页时只露出静止半页；略越过中线 2px，避免订口刀切竖缝
  if (props.clipSide === 'left') style.clipPath = 'inset(0 calc(50% - 2px) 0 0)'
  else if (props.clipSide === 'right') style.clipPath = 'inset(0 0 0 calc(50% - 2px))'
  return style
})

const viewLayers = computed(() => {
  if (isSpread.value) {
    return mergeSpreadLayers(props.leftContent, props.rightContent)
  }
  const c = hostContent.value
  return (c && c.layers) || []
})

const textboxes = computed(() => viewLayers.value.filter((l) => l && l.type === 'textbox'))
/** 贴图/美纹纸按 layers 顺序叠放（后加的在上）；钉住看 isPinned */
const overlayStack = computed(() => buildOverlayStack(viewLayers.value))
/**
 * 翻页工具：不叠 HTML，只看全量烘焙（层级与翻页中一致）。
 * 贴图/胶带/查看/橡皮：用 HTML 方便操作；拖页动画中一律隐藏。
 */
const showMediaOverlay = computed(() => {
  if (!props.previewStrokes) return false
  const t = props.tool
  return t === 'media' || t === 'tape' || t === 'ticket' || t === 'view' || t === 'eraser'
})

function boxStyle(box) {
  return {
    left: `${(box.x || 0) * 100}%`,
    top: `${(box.y || 0) * 100}%`,
    width: `${(box.w || 0.4) * 100}%`,
    height: `${(box.h || 0.1) * 100}%`,
    color: box.color || props.color,
    // 与 canvas 烘焙一致：fontPx = max(10, fontSize * H)
    fontSize: `${Math.max(10, (box.fontSize || 0.035) * (props.rect.h || 400))}px`,
    fontFamily: resolveTextFontCss(box.fontFamily || props.fontFamily)
  }
}

function textFontId(box) {
  return box.fontFamily || props.fontFamily || 'default'
}

function isJingFont(box) {
  return textFontId(box) === JING_FONT_ID
}

/** contenteditable 常忽略父级 font-family，必须打在自身上 */
function textBodyStyle(box) {
  return {
    fontFamily: resolveTextFontCss(textFontId(box)),
    color: 'inherit',
    fontSize: 'inherit'
  }
}

function stackZ(idx) {
  return 10 + (idx | 0)
}

function mediaStyle(m, idx = 0) {
  const rot = m.rot ? `rotate(${m.rot}rad)` : null
  return {
    left: `${(m.x || 0) * 100}%`,
    top: `${(m.y || 0) * 100}%`,
    width: `${(m.w || 0.32) * 100}%`,
    height: `${(m.h || 0.28) * 100}%`,
    transform: rot || undefined,
    zIndex: stackZ(idx)
  }
}

function ticketStyle(m, idx = 0) {
  const live =
    ticketDragLive.value &&
    (ticketDragLive.value.id === m.id || ticketDragLive.value.id === m._pageId)
      ? ticketDragLive.value
      : null
  const x = live ? live.x : m.x || 0
  const y = live ? live.y : m.y || 0
  // 层叠旋转保留给票面；立体倾角在 TrainTicketCard 内部
  const rot = m.rot ? `rotate(${m.rot}rad)` : null
  return {
    left: `${x * 100}%`,
    top: `${y * 100}%`,
    width: `${(m.w || 0.4) * 100}%`,
    height: `${(m.h || 0.25) * 100}%`,
    transform: rot || undefined,
    zIndex: stackZ(idx),
    willChange: live ? 'left, top' : undefined
  }
}

function ticketWidthPx(m) {
  return Math.max(80, (m.w || 0.4) * (props.rect.w || 400))
}

function tapeStyle(t, idx = 0) {
  const rot = t.rot || 0
  return {
    left: `${((t.x || 0) + (t.w || 0.12) / 2) * 100}%`,
    top: `${((t.y || 0) + (t.h || 0.058) / 2) * 100}%`,
    width: `${(t.w || 0.12) * 100}%`,
    height: `${(t.h || 0.058) * 100}%`,
    transform: `translate(-50%, -50%) rotate(${rot}rad)`,
    zIndex: stackZ(idx)
  }
}

function tapeBodyStyle(_t) {
  return {
    backgroundImage: `url(${maskingTapeUrl})`
  }
}

function isInspectHidden(m) {
  if (!props.inspectHideId) return false
  const id = m._pageId || m.id
  return id === props.inspectHideId
}

function isPinned(layer) {
  // 只有胶条压在自身上方才固定；盖在上面且无胶条的仍可拿起/移动
  return isLayerPinned(layer, overlayStack.value)
}

/**
 * 写入胶条，严格按 layers 数组做层级（后写入的在上）。
 * - 已有且非 toFront：原地替换，拖动/改长度不抢后加贴图的层级
 * - 新建或 toFront：追加到末尾（压在当前所有内容之上）
 */
function placeTapeInLayers(layers, payload, { toFront = false } = {}) {
  const without = layers.filter((l) => {
    if (!l) return false
    if (l.id === payload.id) return false
    if (typeof l.id === 'string' && (l.id === `${payload.id}_L` || l.id === `${payload.id}_R`)) {
      return false
    }
    return true
  })

  if (!toFront) {
    const idx = layers.findIndex((l) => l && l.id === payload.id)
    if (idx >= 0) {
      without.splice(Math.min(idx, without.length), 0, payload)
      return without
    }
  }
  without.push(payload)
  return without
}

function upsertTapeLayer(layer, { toFront = false } = {}) {
  const payload = {
    id: layer.id,
    type: 'tape',
    space: isSpread.value ? 'spread' : (layer.space || 'page'),
    x: layer.x,
    y: layer.y,
    w: layer.w,
    h: layer.h,
    rot: layer.rot || 0,
    clip: layer.clip || createTapeClip(layer.id)
  }

  if (isSpread.value) {
    // 优先写到「重叠贴图」所在页，避免胶条挂在左页、右页图却盖在胶条上
    let hostSide = null
    for (const l of overlayStack.value) {
      if ((l?.type === 'media' || l?.type === 'ticket') && tapePinsLayer(payload, l)) {
        hostSide = l._side === 'right' ? 'right' : l._side === 'left' ? 'left' : hostSide
      }
    }
    if (!hostSide) {
      const cx = (payload.x || 0) + (payload.w || 0) / 2
      hostSide = cx >= 0.5 ? 'right' : 'left'
    }

    const crosses = mediaCrossesSpine(payload.x || 0, payload.w || 0)
    if (!crosses && (hostSide === 'left' || hostSide === 'right')) {
      const pageNo = hostSide === 'left' ? props.leftPageNo : props.rightPageNo
      const src = hostSide === 'left' ? props.leftContent : props.rightContent
      // 允许单页坐标略超出 [0,1]，否则左侧探出在 *2 后被钳成 0，出现「左空气墙」
      const pw = Math.min(1.2, Math.max(0.06, (payload.w || 0.12) * 2))
      const mapped =
        hostSide === 'left'
          ? {
              x: (payload.x || 0) * 2,
              w: pw,
              y: payload.y,
              h: payload.h
            }
          : {
              x: ((payload.x || 0) - 0.5) * 2,
              w: pw,
              y: payload.y,
              h: payload.h
            }
      const pageTape = {
        ...payload,
        space: 'page',
        x: mapped.x,
        y: mapped.y,
        w: mapped.w,
        h: mapped.h
      }
      if (pageNo) {
        emitPage(pageNo, placeTapeInLayers(clonePageLayers(src), pageTape, { toFront }))
      }
      // 清掉另一侧 / 左页 spread 残留
      const otherNo = hostSide === 'left' ? props.rightPageNo : props.leftPageNo
      const otherSrc = hostSide === 'left' ? props.rightContent : props.leftContent
      if (otherNo && (otherSrc?.layers || []).some((l) => l && l.id === payload.id)) {
        emitPage(
          otherNo,
          clonePageLayers(otherSrc).filter((l) => l.id !== payload.id)
        )
      }
      if (hostSide === 'right' && props.leftPageNo) {
        const leftHas = (props.leftContent?.layers || []).some(
          (l) => l && l.id === payload.id && l.space === 'spread'
        )
        if (leftHas) {
          emitPage(
            props.leftPageNo,
            clonePageLayers(props.leftContent).filter((l) => l.id !== payload.id)
          )
        }
      }
      return
    }

    const leftNo = props.leftPageNo
    const rightNo = props.rightPageNo
    const placed = placeTapeInLayers(
      clonePageLayers(props.leftContent),
      { ...payload, space: 'spread' },
      { toFront }
    )
    if (leftNo) emitPage(leftNo, placed)

    const rightSrc = (props.rightContent && props.rightContent.layers) || []
    const needClean = rightSrc.some(
      (l) =>
        l &&
        (l.id === payload.id ||
          l.id === `${payload.id}_L` ||
          l.id === `${payload.id}_R`)
    )
    if (needClean && rightNo) {
      emitPage(
        rightNo,
        clonePageLayers(props.rightContent).filter(
          (l) =>
            l.id !== payload.id &&
            l.id !== `${payload.id}_L` &&
            l.id !== `${payload.id}_R`
        )
      )
    }
    return
  }

  emitPage(
    hostPageNo.value,
    placeTapeInLayers(clonePageLayers(hostContent.value), payload, { toFront })
  )
}

function exitFsIfNeeded() {
  const fs = document.fullscreenElement || document.webkitFullscreenElement
  if (!fs) return
  const exit = document.exitFullscreen || document.webkitExitFullscreen
  try {
    exit?.call(document)
  } catch { /* ignore */ }
}

function mediaSrc(m) {
  // 显示用中图/原图，不用网格小缩略图
  return resolveMediaUrl(m.src || m.thumbSrc || '')
}

function mediaThumbSrc(m) {
  if (!m || m.kind === 'video') return ''
  const thumb = m.thumbSrc || ''
  const full = m.src || ''
  if (!thumb || thumb === full) return ''
  return resolveMediaUrl(thumb)
}

function mediaPoster(m) {
  // 仅视频封面可用小图；图片勿走 thumb
  if (m?.kind === 'video') return resolveMediaUrl(m.thumbSrc || '')
  return resolveMediaUrl(m.src || m.thumbSrc || '')
}

function isMediaReady(m) {
  if (!m?.id) return false
  // 无独立缩略图时直接显示大图，避免一直透明
  if (!mediaThumbSrc(m)) return true
  return mediaReadyIds.value.has(m.id)
}

function markMediaReady(id) {
  if (!id || mediaReadyIds.value.has(id)) return
  const next = new Set(mediaReadyIds.value)
  next.add(id)
  mediaReadyIds.value = next
}

/** 贴图是否压住订口（对开坐标） */
function mediaCrossesSpine(x, w) {
  return x < 0.5 - 0.004 && x + w > 0.5 + 0.004
}

/** 对开视图坐标 → 单页坐标（完全落在一侧时） */
function spreadMediaToPage(x, y, w, h) {
  const cx = x + w / 2
  if (cx < 0.5) {
    let px = Math.min(1, Math.max(0, x * 2))
    let pw = Math.min(0.92, Math.max(0.12, w * 2))
    // 钳在单页内，避免「差一点点跨缝」又被裁掉
    if (px + pw > 1) pw = Math.max(0.12, 1 - px)
    return { side: 'left', x: px, w: pw, y, h }
  }
  let px = Math.min(1, Math.max(0, (x - 0.5) * 2))
  let pw = Math.min(0.92, Math.max(0.12, w * 2))
  if (px + pw > 1) pw = Math.max(0.12, 1 - px)
  return { side: 'right', x: px, w: pw, y, h }
}

/** 原地更新图层；toFront 时才提到最上层（避免盖住已贴的美纹纸） */
function replaceOrAppendLayer(layers, payload, toFront = false) {
  const idx = layers.findIndex((l) => l && l.id === payload.id)
  if (idx < 0) return [...layers, payload]
  if (toFront) {
    const next = layers.filter((l) => l.id !== payload.id)
    next.push(payload)
    return next
  }
  const next = layers.slice()
  next[idx] = payload
  return next
}

function upsertMediaLayer(layer, { toFront = false } = {}) {
  const id = layer.id
  const base = {
    id,
    type: 'media',
    rot: layer.rot || 0,
    kind: layer.kind || 'image',
    src: layer.src || '',
    thumbSrc: layer.thumbSrc || '',
    backSrc: layer.backSrc || '',
    photoId: layer.photoId ?? null,
    fileName: layer.fileName || '',
    aspect: layer.aspect || null
  }

  if (isSpread.value) {
    const box0 = clampMediaRect(
      layer.x || 0,
      layer.y || 0,
      layer.w || 0.32,
      layer.h || 0.28,
      { maxW: 0.55, maxH: 0.7 }
    )
    const x = box0.x
    const y = box0.y
    const w = box0.w
    const h = box0.h

    // 跨订口：必须存 space:spread，翻页时左右页各烘焙半幅，否则右半会被右页盖住
    if (mediaCrossesSpine(x, w)) {
      const spreadBox = clampMediaRect(x, y, Math.min(0.55, Math.max(0.08, w)), h, {
        maxW: 0.55,
        maxH: 0.62
      })
      upsertSpreadLayer(
        {
          ...base,
          space: 'spread',
          ...spreadBox
        },
        { toFront }
      )
      return
    }

    const mapped = spreadMediaToPage(x, y, w, h)
    const pageNo = mapped.side === 'left' ? props.leftPageNo : props.rightPageNo
    const src = mapped.side === 'left' ? props.leftContent : props.rightContent
    const otherNo = mapped.side === 'left' ? props.rightPageNo : props.leftPageNo
    const otherSrc = mapped.side === 'left' ? props.rightContent : props.leftContent
    const pageBox = clampMediaRect(mapped.x, mapped.y, mapped.w, mapped.h)
    const payload = {
      ...base,
      space: 'page',
      ...pageBox
    }
    emitPage(pageNo, replaceOrAppendLayer(clonePageLayers(src), payload, toFront))
    // 从另一页 / 左页 spread 残留里清掉同 id
    if (otherNo && (otherSrc?.layers || []).some((l) => l && l.id === id)) {
      emitPage(
        otherNo,
        clonePageLayers(otherSrc).filter((l) => l.id !== id)
      )
    }
    // 若原先挂在左页 spread，也要清掉
    if (mapped.side === 'right' && props.leftPageNo) {
      const leftLayers = (props.leftContent?.layers || [])
      if (leftLayers.some((l) => l && l.id === id && l.space === 'spread')) {
        emitPage(
          props.leftPageNo,
          clonePageLayers(props.leftContent).filter((l) => l.id !== id)
        )
      }
    }
    return
  }

  const pageBox = clampMediaRect(layer.x, layer.y, layer.w, layer.h)
  const payload = {
    ...base,
    space: 'page',
    ...pageBox
  }
  emitPage(
    hostPageNo.value,
    replaceOrAppendLayer(clonePageLayers(hostContent.value), payload, toFront)
  )
}

function upsertTicketLayer(layer, { toFront = false, bake = false } = {}) {
  const id = layer.id
  const aspect = layer.aspect || TICKET_ASPECT
  // 拖动时保留原 data/style 引用，避免触发票面重绘
  const data = layer.data ? layer.data : normalizeTicketData()
  const style = layer.style ? layer.style : normalizeStyleConfig()
  const base = {
    id,
    type: 'ticket',
    rot: layer.rot || 0,
    aspect,
    data,
    style,
    face: layer.face || 'front'
  }
  if (bake) ensureTicketBake(base, () => emit('ticket-rendered'))

  if (isSpread.value) {
    const size = defaultTicketSize(true)
    const box0 = clampMediaRect(
      layer.x || 0,
      layer.y || 0,
      layer.w || size.w,
      layer.h || size.h,
      { maxW: 0.55, maxH: 0.7 }
    )
    const x = box0.x
    const y = box0.y
    const w = box0.w
    const h = box0.h

    if (mediaCrossesSpine(x, w)) {
      const spreadBox = clampMediaRect(x, y, Math.min(0.55, Math.max(0.08, w)), h, {
        maxW: 0.55,
        maxH: 0.62
      })
      upsertSpreadLayer({ ...base, space: 'spread', ...spreadBox }, { toFront })
      return
    }

    const mapped = spreadMediaToPage(x, y, w, h)
    const pageNo = mapped.side === 'left' ? props.leftPageNo : props.rightPageNo
    const src = mapped.side === 'left' ? props.leftContent : props.rightContent
    const otherNo = mapped.side === 'left' ? props.rightPageNo : props.leftPageNo
    const otherSrc = mapped.side === 'left' ? props.rightContent : props.leftContent
    // 落到单页时用默认页内尺寸，避免跨坐标缩放
    const pageSize = defaultTicketSize(false)
    const pageBox = clampMediaRect(mapped.x, mapped.y, pageSize.w, pageSize.h)
    emitPage(
      pageNo,
      replaceOrAppendLayer(clonePageLayers(src), { ...base, space: 'page', ...pageBox }, toFront)
    )
    if (otherNo && (otherSrc?.layers || []).some((l) => l && l.id === id)) {
      emitPage(otherNo, clonePageLayers(otherSrc).filter((l) => l.id !== id))
    }
    if (mapped.side === 'right' && props.leftPageNo) {
      const leftLayers = props.leftContent?.layers || []
      if (leftLayers.some((l) => l && l.id === id && l.space === 'spread')) {
        emitPage(
          props.leftPageNo,
          clonePageLayers(props.leftContent).filter((l) => l.id !== id)
        )
      }
    }
    return
  }

  const size = defaultTicketSize(false)
  const pageBox = clampMediaRect(
    layer.x,
    layer.y,
    layer.w || size.w,
    layer.h || size.h
  )
  emitPage(
    hostPageNo.value,
    replaceOrAppendLayer(
      clonePageLayers(hostContent.value),
      { ...base, space: 'page', ...pageBox },
      toFront
    )
  )
}

function placeTicketAt(nx, ny) {
  const size = defaultTicketSize(false)
  // 对开：点落在哪侧就挂哪页；单页直接挂当前页
  if (isSpread.value) {
    const side = nx < 0.5 ? 'left' : 'right'
    const pageNo = side === 'left' ? props.leftPageNo : props.rightPageNo
    const src = side === 'left' ? props.leftContent : props.rightContent
    if (!pageNo) return
    const localX = side === 'left' ? nx * 2 : (nx - 0.5) * 2
    const localY = ny
    const ticket = createTicketLayer({
      id: newId('tk'),
      pageX: localX - size.w / 2,
      pageY: localY - size.h / 2,
      rot: 0
    })
    emitPage(pageNo, [...clonePageLayers(src), ticket])
    selectedId.value = ticket.id
    ensureTicketBake(ticket, () => emit('ticket-rendered'))
    return
  }
  const ticket = createTicketLayer({
    id: newId('tk'),
    pageX: nx - size.w / 2,
    pageY: ny - size.h / 2,
    rot: 0
  })
  emitPage(hostPageNo.value, [...clonePageLayers(hostContent.value), ticket])
  selectedId.value = ticket.id
  ensureTicketBake(ticket, () => emit('ticket-rendered'))
}

function onMediaFullLoad(e, m) {
  markMediaReady(m?.id)
  onMediaImgLoad(e, m)
}

function onMediaImgLoad(e, m) {
  const img = e?.target
  if (!img?.naturalWidth || !img.naturalHeight) return
  const aspect = img.naturalWidth / img.naturalHeight
  if (!aspect || !isFinite(aspect)) return
  const w = m.w || 0.42
  // 视图可能是对开坐标：用当前显示宽重算高
  const expectH = mediaHeightForWidth(w, aspect, isSpread.value)
  const curH = m.h || 0
  if (Math.abs(curH - expectH) / Math.max(expectH, 1e-6) < 0.12) {
    if (!m.aspect) upsertMediaLayer({ ...m, aspect })
    return
  }
  upsertMediaLayer({ ...m, aspect, h: expectH })
}

function inkCssSize() {
  return {
    w: Math.max(1, Math.round(props.rect.w || 1)),
    h: Math.max(1, Math.round(props.rect.h || 1))
  }
}

function inkSpace() {
  return isSpread.value ? 'spread' : 'page'
}

function ensureGlEngine() {
  const cv = glRef.value
  if (!cv) return null
  if (!glEngine.value) {
    try {
      glEngine.value = new WebGLBrushEngine(cv)
    } catch (e) {
      console.warn('[diary] WebGL brush unavailable, fallback 2d', e)
      return null
    }
  }
  return glEngine.value
}

function syncGlBrushParams(engine) {
  if (!engine) return
  engine.setBrush(props.brushId || 'pen')
  engine.setColor(props.color)
  // 画笔：纸面已有 inkRaster，GL 只叠当前笔；橡皮：要看完整 accum
  engine.liveMode = props.tool === 'pen' ? 'stroke' : 'full'
  const { w } = inkCssSize()
  const widthNorm = isSpread.value ? (props.penWidth || 0.008) * 0.5 : props.penWidth || 0.008
  // 半径 ≈ 线宽的一半；再乘全局加粗，避免整体过细（各笔 widthMul 仍保留相对差）
  const GLOBAL_SIZE = 1.35
  engine.setBaseRadiusPx(Math.max(2.8, widthNorm * w * 0.55 * GLOBAL_SIZE))
}

async function reloadGlAccum() {
  const engine = ensureGlEngine()
  if (!engine) return
  const space = inkSpace()
  const layers = viewLayers.value || []
  const ink = layers.find((l) => l && l.type === 'inkRaster' && (l.space === space || (!l.space && space === 'page')))
    || findInkRaster(
      isSpread.value ? (props.leftContent?.layers || []) : (hostContent.value?.layers || []),
      space
    )
  if (!ink?.src) {
    engine.clearAccum()
    engine.present()
    return
  }
  const img = await loadInkImage(ink.src)
  if (img) engine.loadAccumFromImage(img)
  else {
    engine.clearAccum()
    engine.present()
  }
}

function commitGlInkRaster() {
  const engine = glEngine.value
  if (!engine) return
  const src = engine.exportAccumDataUrl(1024)
  const space = inkSpace()
  // 先预热图片缓存，再 emit；翻页 bake 才能同步 drawImage
  warmInkCache(src).then(() => {
    if (isSpread.value) {
      const leftLayers = upsertInkRaster(clonePageLayers(props.leftContent), { src, space: 'spread' })
      emitPage(props.leftPageNo, leftLayers)
      const rightLayers = (clonePageLayers(props.rightContent) || []).filter(
        (l) => !(l && l.type === 'inkRaster')
      )
      if (props.rightPageNo) emitPage(props.rightPageNo, rightLayers)
      return
    }
    const layers = upsertInkRaster(clonePageLayers(hostContent.value), { src, space: 'page' })
    emitPage(hostPageNo.value, layers)
  })
}

function syncCanvasSize() {
  const cv = drawRef.value
  const { w, h } = inkCssSize()
  const dpr = Math.min(2, window.devicePixelRatio || 1)
  if (cv) {
    const bw = Math.max(1, Math.round(w * dpr))
    const bh = Math.max(1, Math.round(h * dpr))
    if (cv.width !== bw || cv.height !== bh) {
      cv.width = bw
      cv.height = bh
    }
    cv.style.width = `${w}px`
    cv.style.height = `${h}px`
  }
  const engine = ensureGlEngine()
  if (engine) {
    engine.resize(w, h, dpr)
    syncGlBrushParams(engine)
    reloadGlAccum()
  }
  redrawInk()
}

function redrawInk() {
  const cv = drawRef.value
  if (!cv) return
  const g = cv.getContext('2d')
  const { w, h } = inkCssSize()
  const dpr = Math.min(2, window.devicePixelRatio || 1)
  g.setTransform(dpr, 0, 0, dpr, 0, 0)
  g.clearRect(0, 0, w, h)
  // 画笔/橡皮：inkRaster 由 WebGL accum 显示；这里只补旧版矢量 stroke
  const strokeOnHtml = props.previewStrokes && (props.tool === 'pen' || props.tool === 'eraser')
  if (strokeOnHtml) {
    for (const layer of viewLayers.value) {
      if (layer && layer.type === 'stroke') {
        paintStrokeOnCtx(g, layer, w, h, 1)
      }
    }
  }
  // 无 WebGL 时的回退：仍用 2D 画当前草稿
  if (!glEngine.value) {
    const d = drafting.value
    if (!d || !d.points || !d.points.length) return
    const showW = isSpread.value ? (d.width || props.penWidth) * 0.5 : (d.width || props.penWidth)
    paintStrokeOnCtx(g, { ...d, width: showW }, w, h, 1)
  }
}

function readPressure(e) {
  // 鼠标无压感，固定中档，保证粗细与改前一致
  if (e.pointerType === 'mouse') return 0.5
  const p = e.pressure
  if (p == null || p <= 0) return 0.5
  return Math.min(1, Math.max(0.05, p))
}

function localNorm(e) {
  const el = drawRef.value
  const r = el.getBoundingClientRect()
  const x = (e.clientX - r.left) / Math.max(1, r.width)
  const y = (e.clientY - r.top) / Math.max(1, r.height)
  return {
    x: Math.min(1, Math.max(0, x)),
    y: Math.min(1, Math.max(0, y)),
    nx: x,
    ny: y,
    pressure: readPressure(e)
  }
}

function clonePageLayers(content) {
  const layers = (content && content.layers) || []
  return layers.map((l) => ({
    ...l,
    points: l.points ? l.points.map((p) => [...p]) : undefined
  }))
}

function emitPage(pageNo, layers) {
  if (!pageNo) return
  emit('update-content', {
    pageNo,
    content: { v: 1, layers }
  })
}

/** 在宿主页写入/更新一条 space:spread 图层；并清掉左右页旧版拆笔 */
function upsertSpreadLayer(layer, { toFront = false } = {}) {
  const hostNo = hostPageNo.value
  const leftNo = props.leftPageNo
  const rightNo = props.rightPageNo
  const payload = { ...layer, space: 'spread' }

  if (isSpread.value) {
    emitPage(leftNo, replaceOrAppendLayer(clonePageLayers(props.leftContent), payload, toFront))

    // 仅当右页仍残留同 id / 旧拆笔时才回写，避免无意义覆盖
    const rightSrc = (props.rightContent && props.rightContent.layers) || []
    const needClean = rightSrc.some(
      (l) =>
        l &&
        (l.id === layer.id ||
          l.id === `${layer.id}_L` ||
          l.id === `${layer.id}_R`)
    )
    if (needClean) {
      const rightLayers = clonePageLayers(props.rightContent).filter((l) => {
        if (l.id === layer.id) return false
        if (typeof l.id === 'string' && (l.id === `${layer.id}_L` || l.id === `${layer.id}_R`)) {
          return false
        }
        return true
      })
      emitPage(rightNo, rightLayers)
    }
  } else {
    emitPage(
      hostNo,
      replaceOrAppendLayer(
        clonePageLayers(hostContent.value),
        { ...layer, space: layer.space || 'page' },
        toFront
      )
    )
  }
}

function removeViewLayer(viewLayer) {
  const id = viewLayer._pageId || viewLayer.id
  if (viewLayer.space === 'spread' || viewLayer._side === 'spread') {
    const leftLayers = clonePageLayers(props.leftContent).filter(
      (l) => l.id !== id && l.id !== `${id}_L` && l.id !== `${id}_R`
    )
    const rightLayers = clonePageLayers(props.rightContent).filter(
      (l) => l.id !== id && l.id !== `${id}_L` && l.id !== `${id}_R`
    )
    if (props.leftPageNo) emitPage(props.leftPageNo, leftLayers)
    if (props.rightPageNo) emitPage(props.rightPageNo, rightLayers)
    return
  }
  if (isSpread.value) {
    const side = viewLayer._side
    const pageNo = side === 'left' ? props.leftPageNo : props.rightPageNo
    const src = side === 'left' ? props.leftContent : props.rightContent
    emitPage(pageNo, clonePageLayers(src).filter((l) => l.id !== id))
    return
  }
  emitPage(hostPageNo.value, clonePageLayers(hostContent.value).filter((l) => l.id !== id))
}

function onDrawDown(e) {
  if (!enabled.value || props.tool === 'turn') return
  if (e.button != null && e.button !== 0) return
  if ((props.rect.w || 0) < 8 || (props.rect.h || 0) < 8) return
  const p = localNorm(e)

  // 模式隔离：非翻页工具不在页缘转发翻页，各工具只做自己的事
  if (props.tool === 'eraser') {
    erasing.value = {
      id: e.pointerId,
      removed: new Set(),
      inkDirty: false
    }
    eraseAtPoint(p.x, p.y, erasing.value.removed)
    const engine = ensureGlEngine()
    if (engine) {
      syncGlBrushParams(engine)
      engine.eraseAt(p.x, p.y, isSpread.value ? 0.016 : 0.02)
      erasing.value.inkDirty = true
      glErasing.value = true
    }
    try {
      drawRef.value?.setPointerCapture?.(e.pointerId)
    } catch { /* ignore */ }
    e.preventDefault()
    e.stopPropagation()
    return
  }

  if (props.tool === 'text') {
    const box = {
      id: newId('t'),
      type: 'textbox',
      space: isSpread.value ? 'spread' : 'page',
      x: Math.min(0.85, Math.max(0.02, p.x - 0.02)),
      y: Math.min(0.88, Math.max(0.02, p.y - 0.02)),
      w: isSpread.value ? 0.28 : 0.4,
      h: 0.1,
      text: '',
      fontSize: 0.035,
      fontFamily: props.fontFamily || 'default',
      color: props.color
    }
    if (isSpread.value) upsertSpreadLayer(box)
    else {
      const layers = clonePageLayers(hostContent.value)
      layers.push(box)
      emitPage(hostPageNo.value, layers)
    }
    selectedId.value = box.id
    nextTick(() => {
      const el = drawRef.value?.parentElement?.querySelector(`.text-body[data-id="${box.id}"]`)
      el?.focus?.()
    })
    e.preventDefault()
    e.stopPropagation()
    return
  }

  if (props.tool === 'pen') {
    const engine = ensureGlEngine()
    if (engine) {
      syncGlBrushParams(engine)
      glDrawing.value = true
      drafting.value = null
      engine.beginStroke(p.x, p.y, p.pressure ?? 0.5)
    } else {
      drafting.value = {
        id: newId('s'),
        type: 'stroke',
        tool: 'pen',
        brush: props.brushId || 'pen',
        color: props.color,
        width: props.penWidth,
        points: [[p.x, p.y, p.pressure]]
      }
      redrawInk()
    }
    try {
      drawRef.value?.setPointerCapture?.(e.pointerId)
    } catch { /* ignore */ }
    e.preventDefault()
    e.stopPropagation()
    return
  }

  // 美纹纸：在空白处拖出一条（长度/角度随拖动）
  if (props.tool === 'tape') {
    selectedId.value = null
    const id = newId('tp')
    const thick = defaultTapeThick(isSpread.value)
    const geo = tapeFromDrag(p.x, p.y, p.x + 0.001, p.y, thick)
    draftingTape.value = {
      id,
      pointerId: e.pointerId,
      x0: p.x,
      y0: p.y,
      ...geo,
      clip: createTapeClip(id)
    }
    try {
      drawRef.value?.setPointerCapture?.(e.pointerId)
    } catch { /* ignore */ }
    e.preventDefault()
    e.stopPropagation()
    return
  }

  // 图片模式点空白处 → 打开导入
  if (props.tool === 'media') {
    selectedId.value = null
    emit('request-import')
    e.preventDefault()
    e.stopPropagation()
    return
  }

  // 火车票：点空白处放置一张默认尺寸车票
  if (props.tool === 'ticket') {
    selectedId.value = null
    placeTicketAt(p.x, p.y)
    e.preventDefault()
    e.stopPropagation()
  }
}

function eraseAtPoint(x, y, removedSet) {
  const hitR = isSpread.value ? 0.018 : 0.022
  const layers = viewLayers.value
  for (let i = layers.length - 1; i >= 0; i--) {
    const l = layers[i]
    const id = l._pageId || l.id
    if (removedSet && removedSet.has(id)) continue
    const hit =
      (l.type === 'tape' && hitTestTape(l, x, y)) ||
      (l.type === 'textbox' && hitTestTextbox(l, x, y)) ||
      (l.type === 'media' && hitTestMedia(l, x, y)) ||
      (l.type === 'ticket' && hitTestTicket(l, x, y)) ||
      (l.type === 'stroke' && hitTestStroke(l, x, y, hitR))
    if (!hit) continue
    if (removedSet) removedSet.add(id)
    removeViewLayer(l)
    break
  }
}

function onDrawMove(e) {
  if (erasing.value && (e.pointerId == null || e.pointerId === erasing.value.id)) {
    const p = localNorm(e)
    eraseAtPoint(p.x, p.y, erasing.value.removed)
    if (glEngine.value) {
      glEngine.value.eraseAt(p.x, p.y, isSpread.value ? 0.016 : 0.02)
      erasing.value.inkDirty = true
    }
    return
  }
  if (draftingTape.value && (e.pointerId == null || e.pointerId === draftingTape.value.pointerId)) {
    const p = localNorm(e)
    const d = draftingTape.value
    const thick = d.h || defaultTapeThick(isSpread.value)
    const geo = tapeFromDrag(d.x0, d.y0, p.x, p.y, thick)
    draftingTape.value = { ...d, ...geo }
    return
  }
  if (glDrawing.value && glEngine.value) {
    // 合并 coalesced 采样，整段只 present 一次，减轻书写卡顿
    const engine = glEngine.value
    const coalesced =
      typeof e.getCoalescedEvents === 'function' ? e.getCoalescedEvents() : null
    if (coalesced && coalesced.length > 1) {
      const last = coalesced.length - 1
      for (let i = 0; i < coalesced.length; i++) {
        const p = localNorm(coalesced[i])
        engine.moveStroke(p.x, p.y, p.pressure ?? 0.5, i === last)
      }
    } else {
      const p = localNorm(e)
      engine.moveStroke(p.x, p.y, p.pressure ?? 0.5)
    }
    return
  }
  if (!drafting.value) return
  const p = localNorm(e)
  const brush = getBrushPreset(drafting.value.brush || props.brushId || 'pen')
  const step = Math.max(0.002, (drafting.value.width || props.penWidth) * (brush.widthMul || 1) * 0.35)
  drafting.value.points = densifyStrokePoints(
    drafting.value.points,
    [p.x, p.y, p.pressure],
    Math.max(step, 0.0035)
  )
  redrawInk()
}

function onDrawUp(e) {
  if (erasing.value) {
    if (e?.pointerId != null && e.pointerId !== erasing.value.id) return
    const dirty = erasing.value.inkDirty
    erasing.value = null
    glErasing.value = false
    if (dirty && glEngine.value) commitGlInkRaster()
    return
  }
  if (draftingTape.value) {
    if (e?.pointerId != null && e.pointerId !== draftingTape.value.pointerId) return
    const d = draftingTape.value
    draftingTape.value = null
    if ((d.w || 0) < 0.035) return
    upsertTapeLayer({
      id: d.id,
      x: d.x,
      y: d.y,
      w: d.w,
      h: d.h,
      rot: d.rot,
      clip: d.clip
    })
    selectedId.value = d.id
    return
  }
  if (glDrawing.value && glEngine.value) {
    glDrawing.value = false
    if (glEngine.value.endStroke()) commitGlInkRaster()
    return
  }
  const d = drafting.value
  if (!d) return
  drafting.value = null
  const pts = simplifyStroke(d.points, isSpread.value ? 0.0008 : 0.001)
  redrawInk()
  if (!pts.length) return

  if (isSpread.value) {
    upsertSpreadLayer({
      id: d.id,
      type: 'stroke',
      space: 'spread',
      tool: 'pen',
      brush: d.brush || props.brushId || 'pen',
      color: d.color,
      width: d.width || props.penWidth,
      points: pts
    })
    return
  }
  const layers = clonePageLayers(hostContent.value)
  layers.push({ ...d, space: 'page', points: pts })
  emitPage(hostPageNo.value, layers)
}

function onTextFocus(box) {
  selectedId.value = box.id
  emit('text-select', {
    id: box._pageId || box.id,
    color: box.color || props.color,
    fontFamily: box.fontFamily || props.fontFamily || 'default'
  })
}

function liveTextOf(box) {
  const liveEl = drawRef.value?.parentElement?.querySelector(`.text-body[data-id="${box.id}"]`)
  return liveEl
    ? (liveEl.innerText || '').replace(/\u00a0/g, ' ')
    : box.text || ''
}

/** 把工具栏颜色写到当前选中文字框 */
function applyColorToSelectedTextbox(color) {
  const next = color || props.color
  if (!next) return
  const id = selectedId.value
  if (!id) return
  const box = textboxes.value.find((b) => b.id === id || b._pageId === id)
  if (!box) return
  const prev = (box.color || '').toLowerCase()
  if (prev === String(next).toLowerCase()) return

  const text = liveTextOf(box)
  const fontSize = box.fontSize || 0.035
  const fontFamily = box.fontFamily || props.fontFamily || 'default'
  const payload = {
    id: box._pageId || box.id,
    type: 'textbox',
    x: box.x,
    y: box.y,
    w: box.w,
    h: box.h,
    text,
    fontSize,
    fontFamily,
    color: next
  }

  if (box.space === 'spread' || box._side === 'spread') {
    upsertSpreadLayer({ ...payload, space: 'spread' })
    return
  }
  if (isSpread.value) {
    const side = box._side
    const pageNo = side === 'left' ? props.leftPageNo : props.rightPageNo
    const src = side === 'left' ? props.leftContent : props.rightContent
    const layers = clonePageLayers(src)
    const idx = layers.findIndex((l) => l.id === payload.id)
    if (idx < 0) return
    layers[idx] = { ...layers[idx], color: next, text }
    emitPage(pageNo, layers)
    return
  }
  const layers = clonePageLayers(hostContent.value)
  const idx = layers.findIndex((l) => l.id === payload.id)
  if (idx < 0) return
  layers[idx] = { ...layers[idx], color: next, text }
  emitPage(hostPageNo.value, layers)
}

/** 一次写回当前页所有文字框字体，避免多次 emit 互相覆盖 */
function applyFontToAllTextboxes(fontFamily) {
  const nextFont = fontFamily || props.fontFamily || 'default'
  const boxes = textboxes.value
  if (!boxes.length) return

  if (isSpread.value) {
    let leftLayers = clonePageLayers(props.leftContent)
    const rightLayers = clonePageLayers(props.rightContent)
    let leftChanged = false
    let rightChanged = false

    for (const box of boxes) {
      const id = box._pageId || box.id
      const liveText = liveTextOf(box)
      if (box.space === 'spread' || box._side === 'spread') {
        const payload = {
          id,
          type: 'textbox',
          space: 'spread',
          x: box.x,
          y: box.y,
          w: box.w,
          h: box.h,
          text: liveText,
          fontSize: box.fontSize || 0.035,
          fontFamily: nextFont,
          color: box.color || props.color
        }
        leftLayers = replaceOrAppendLayer(leftLayers, payload, false)
        leftChanged = true
        continue
      }
      const side = box._side
      const layers = side === 'left' ? leftLayers : rightLayers
      const idx = layers.findIndex((l) => l.id === id)
      if (idx < 0) continue
      if ((layers[idx].fontFamily || 'default') === nextFont && layers[idx].text === liveText) {
        continue
      }
      layers[idx] = { ...layers[idx], fontFamily: nextFont, text: liveText }
      if (side === 'left') leftChanged = true
      else rightChanged = true
    }
    if (leftChanged) emitPage(props.leftPageNo, leftLayers)
    if (rightChanged) emitPage(props.rightPageNo, rightLayers)
    return
  }

  const layers = clonePageLayers(hostContent.value)
  let changed = false
  for (const box of boxes) {
    const id = box._pageId || box.id
    const liveText = liveTextOf(box)
    const idx = layers.findIndex((l) => l.id === id)
    if (idx < 0) continue
    if ((layers[idx].fontFamily || 'default') === nextFont && layers[idx].text === liveText) continue
    layers[idx] = { ...layers[idx], fontFamily: nextFont, text: liveText }
    changed = true
  }
  if (changed) emitPage(hostPageNo.value, layers)
}

function onTextBlur(e, box) {
  // 失焦后仍保留选中，方便立刻改工具栏字体
  const text = (e.target.innerText || '').replace(/\u00a0/g, ' ')
  const id = box._pageId || box.id
  if (!text.trim()) {
    selectedId.value = null
    removeViewLayer(box)
    return
  }
  if (box.space === 'spread' || box._side === 'spread' || isSpread.value && (box.space === 'spread' || box._host)) {
    const cur = viewLayers.value.find((l) => (l._pageId || l.id) === id)
    if (cur && cur.text === text) return
    upsertSpreadLayer({
      id,
      type: 'textbox',
      space: 'spread',
      x: box.x,
      y: box.y,
      w: box.w,
      h: box.h,
      text,
      fontSize: box.fontSize || 0.035,
      fontFamily: box.fontFamily || props.fontFamily || 'default',
      color: box.color || props.color
    })
    return
  }
  if (isSpread.value) {
    const side = box._side
    const pageNo = side === 'left' ? props.leftPageNo : props.rightPageNo
    const src = side === 'left' ? props.leftContent : props.rightContent
    const layers = clonePageLayers(src)
    const idx = layers.findIndex((l) => l.id === id)
    if (idx < 0) return
    if (layers[idx].text === text) return
    layers[idx] = { ...layers[idx], text }
    emitPage(pageNo, layers)
    return
  }
  const layers = clonePageLayers(hostContent.value)
  const idx = layers.findIndex((l) => l.id === id)
  if (idx < 0) return
  if (layers[idx].text === text) return
  layers[idx] = { ...layers[idx], text }
  emitPage(hostPageNo.value, layers)
}

function onBoxPointerDown(e, box) {
  if (props.tool === 'eraser') {
    removeViewLayer(box)
    e.preventDefault()
    return
  }
  if (isPinned(box)) {
    e.preventDefault()
  }
}

function emitInspect(m, el) {
  const rect = el?.getBoundingClientRect?.()
  if (!rect) {
    emit('inspect-media', { layer: m, rect: null })
    return
  }
  // 用布局宽高（非旋转 AABB），拿起后与页上贴图尺寸一致
  const boxW = el.offsetWidth || rect.width
  const boxH = el.offsetHeight || rect.height
  emit('inspect-media', {
    layer: m,
    rect: {
      left: rect.left,
      top: rect.top,
      width: boxW,
      height: boxH,
      centerX: rect.left + rect.width / 2,
      centerY: rect.top + rect.height / 2
    }
  })
}

function onVideoPointerDown(e, m) {
  if (isPinned(m)) {
    e.preventDefault()
    return
  }
  if (props.tool === 'view') {
    emitInspect(m, e.currentTarget?.closest?.('.media-box') || e.currentTarget)
    e.preventDefault()
  }
  // 贴图模式留给原生控件，不开始拖动
}

/** 日记本内双击：禁止视频全屏，改为拿起查看 */
function onMediaDblClick(e, m) {
  e.preventDefault()
  e.stopPropagation()
  exitFsIfNeeded()
  if (props.tool === 'eraser') return
  if (isPinned(m)) return
  const box = e.currentTarget?.closest?.('.media-box') || e.currentTarget
  emitInspect(m, box)
}

function onMediaPointerDown(e, m) {
  if (props.tool === 'eraser') {
    removeViewLayer(m)
    e.preventDefault()
    return
  }
  if (isPinned(m)) {
    e.preventDefault()
    return
  }
  if (props.tool === 'view') {
    emitInspect(m, e.currentTarget)
    e.preventDefault()
    return
  }
  if (props.tool === 'media') {
    selectedId.value = m.id
    onMediaDragStart(e, m)
  }
}

function onTicketPointerDown(e, m) {
  if (props.tool === 'eraser') {
    removeViewLayer(m)
    e.preventDefault()
    return
  }
  if (isPinned(m)) {
    e.preventDefault()
    return
  }
  if (props.tool === 'ticket') {
    selectedId.value = m.id
    onTicketDragStart(e, m)
  }
}

function emitTicketInspect(m, el) {
  const rect = el?.getBoundingClientRect?.()
  if (!rect) {
    emit('inspect-ticket', { layer: m, rect: null })
    return
  }
  const boxW = el.offsetWidth || rect.width
  const boxH = el.offsetHeight || rect.height
  emit('inspect-ticket', {
    layer: m,
    rect: {
      left: rect.left,
      top: rect.top,
      width: boxW,
      height: boxH,
      centerX: rect.left + rect.width / 2,
      centerY: rect.top + rect.height / 2
    }
  })
}

function onTicketGearClick(e, m) {
  e.preventDefault()
  e.stopPropagation()
  if (props.tool !== 'ticket') return
  if (isPinned(m)) return
  emit('edit-ticket', {
    layer: m,
    pageNo: m._side === 'right' ? props.rightPageNo : m._side === 'left' ? props.leftPageNo : hostPageNo.value
  })
}

function onTicketDblClick(e, m) {
  e.preventDefault()
  e.stopPropagation()
  if (props.tool === 'eraser') return
  if (isPinned(m)) return
  if (props.tool !== 'ticket' && props.tool !== 'view') return
  // 双击拿起前先结束可能已开始的拖动
  if (dragging.value?.kind === 'ticket') {
    dragging.value = null
    ticketDragLive.value = null
  }
  emitTicketInspect(m, e.currentTarget)
}

function onTicketDragStart(e, m) {
  if (props.tool !== 'ticket') return
  if (isPinned(m)) return
  // 提到上层，但不重烘焙票面
  upsertTicketLayer({ ...m }, { toFront: true, bake: false })
  const p = localNorm(e)
  selectedId.value = m.id
  const id = m._pageId || m.id
  ticketDragLive.value = { id, x: m.x || 0, y: m.y || 0 }
  dragging.value = {
    kind: 'ticket',
    id: e.pointerId,
    box: { ...m },
    ox: p.x - (m.x || 0),
    oy: p.y - (m.y || 0)
  }
  e.currentTarget?.setPointerCapture?.(e.pointerId)
  window.addEventListener('pointermove', onDragMove)
  window.addEventListener('pointerup', onDragEnd)
  window.addEventListener('pointercancel', onDragEnd)
  e.preventDefault()
}

function onTapePointerDown(e, t) {
  if (props.tool === 'eraser') {
    removeViewLayer(t)
    e.preventDefault()
    return
  }
  if (props.tool !== 'tape') return
  selectedId.value = t.id
  onTapeDragStart(e, t)
}

function onTapeDragStart(e, t) {
  if (props.tool !== 'tape') return
  // 拿起胶条时提到最上层，才能重新贴住后加的图；不会在显示时靠几何强行盖住
  upsertTapeLayer({ ...t }, { toFront: true })
  const p = localNorm(e)
  selectedId.value = t.id
  dragging.value = {
    kind: 'tape',
    id: e.pointerId,
    box: { ...t },
    // 用未钳制坐标，才能把胶条拖到/探出页边
    ox: p.nx - (t.x || 0),
    oy: p.ny - (t.y || 0)
  }
  e.currentTarget?.setPointerCapture?.(e.pointerId)
  window.addEventListener('pointermove', onDragMove)
  window.addEventListener('pointerup', onDragEnd)
  window.addEventListener('pointercancel', onDragEnd)
  e.preventDefault()
}

function onTapeLenStart(e, t, end) {
  if (props.tool !== 'tape') return
  selectedId.value = t.id
  const w = t.w || 0.12
  const h = t.h || 0.058
  const cx = (t.x || 0) + w / 2
  const cy = (t.y || 0) + h / 2
  const rot = t.rot || 0
  const hx = Math.cos(rot) * (w / 2)
  const hy = Math.sin(rot) * (w / 2)
  const ax = cx - hx
  const ay = cy - hy
  const bx = cx + hx
  const by = cy + hy
  resizing.value = {
    kind: 'tape-len',
    id: e.pointerId,
    box: { ...t },
    end,
    ax,
    ay,
    bx,
    by
  }
  e.currentTarget?.setPointerCapture?.(e.pointerId)
  window.addEventListener('pointermove', onResizeMove)
  window.addEventListener('pointerup', onResizeEnd)
  window.addEventListener('pointercancel', onResizeEnd)
  e.preventDefault()
}

function onMediaDragStart(e, m) {
  if (props.tool === 'eraser') return
  if (props.tool !== 'media') return
  if (isPinned(m)) return
  // 未固定的图开始拖动时提到上层；已贴胶条的不会走到这里
  upsertMediaLayer({ ...m }, { toFront: true })
  const p = localNorm(e)
  selectedId.value = m.id
  dragging.value = {
    kind: 'media',
    id: e.pointerId,
    box: { ...m },
    ox: p.x - (m.x || 0),
    oy: p.y - (m.y || 0)
  }
  e.currentTarget?.setPointerCapture?.(e.pointerId)
  window.addEventListener('pointermove', onDragMove)
  window.addEventListener('pointerup', onDragEnd)
  window.addEventListener('pointercancel', onDragEnd)
  e.preventDefault()
}

function onMediaResizeStart(e, m) {
  if (props.tool !== 'media') return
  if (isPinned(m)) return
  const p = localNorm(e)
  selectedId.value = m.id
  resizing.value = {
    id: e.pointerId,
    box: { ...m },
    startX: p.x,
    startY: p.y,
    startW: m.w || 0.32,
    startH: m.h || 0.28
  }
  e.currentTarget?.setPointerCapture?.(e.pointerId)
  window.addEventListener('pointermove', onResizeMove)
  window.addEventListener('pointerup', onResizeEnd)
  window.addEventListener('pointercancel', onResizeEnd)
  e.preventDefault()
}

function onTextResizeStart(e, box) {
  if (props.tool !== 'text') return
  const p = localNorm(e)
  selectedId.value = box.id
  resizing.value = {
    kind: 'textbox',
    id: e.pointerId,
    box: { ...box },
    startX: p.x,
    startY: p.y,
    startW: box.w || (isSpread.value ? 0.28 : 0.4),
    startH: box.h || 0.1
  }
  e.currentTarget?.setPointerCapture?.(e.pointerId)
  window.addEventListener('pointermove', onResizeMove)
  window.addEventListener('pointerup', onResizeEnd)
  window.addEventListener('pointercancel', onResizeEnd)
  e.preventDefault()
}

/** 写回文字框几何（拖动缩放时用，保留正文） */
function upsertTextboxGeom(box, { x, y, w, h }) {
  const id = box._pageId || box.id
  const text = liveTextOf(box)
  const fontSize = box.fontSize || 0.035
  const fontFamily = box.fontFamily || props.fontFamily || 'default'
  const color = box.color || props.color

  if (box.space === 'spread' || box._side === 'spread' || isSpread.value && box.space === 'spread') {
    upsertSpreadLayer({
      id,
      type: 'textbox',
      space: 'spread',
      x,
      y,
      w,
      h,
      text,
      fontSize,
      fontFamily,
      color
    })
    return
  }
  if (isSpread.value) {
    const side = box._side
    const pageNo = side === 'left' ? props.leftPageNo : props.rightPageNo
    const src = side === 'left' ? props.leftContent : props.rightContent
    const layers = clonePageLayers(src)
    const idx = layers.findIndex((l) => l.id === id)
    if (idx < 0) return
    layers[idx] = { ...layers[idx], x, y, w, h, text }
    emitPage(pageNo, layers)
    return
  }
  const layers = clonePageLayers(hostContent.value)
  const idx = layers.findIndex((l) => l.id === id)
  if (idx < 0) return
  layers[idx] = { ...layers[idx], x, y, w, h, text }
  emitPage(hostPageNo.value, layers)
}

function onResizeMove(e) {
  const d = resizing.value
  if (!d || (e.pointerId != null && e.pointerId !== d.id)) return
  const p = localNorm(e)

  if (d.kind === 'tape-len') {
    const thick = d.box.h || defaultTapeThick(isSpread.value)
    let x0 = d.ax
    let y0 = d.ay
    let x1 = d.bx
    let y1 = d.by
    if (d.end === 'a') {
      x0 = p.x
      y0 = p.y
    } else {
      x1 = p.x
      y1 = p.y
    }
    const geo = tapeFromDrag(x0, y0, x1, y1, thick)
    upsertTapeLayer({
      ...d.box,
      ...geo,
      clip: d.box.clip
    })
    return
  }

  // 车票固定默认尺寸，不再支持缩放
  if (d.kind === 'ticket') return

  // 文字框：宽高独立缩放，可拉满整页/对开（仅受页缘约束）
  if (d.kind === 'textbox') {
    const minW = isSpread.value ? 0.06 : 0.08
    const minH = 0.05
    const x0 = Math.min(1 - minW, Math.max(0, d.box.x || 0))
    const y0 = Math.min(1 - minH, Math.max(0, d.box.y || 0))
    let nw = Math.max(minW, d.startW + (p.x - d.startX))
    let nh = Math.max(minH, d.startH + (p.y - d.startY))
    nw = Math.min(nw, 1 - x0)
    nh = Math.min(nh, 1 - y0)
    upsertTextboxGeom(d.box, { x: x0, y: y0, w: nw, h: nh })
    return
  }

  const dx = p.x - d.startX
  const dy = p.y - d.startY
  const minW = isSpread.value ? 0.1 : 0.16
  const minH = 0.1
  const maxW = isSpread.value ? 0.45 : 0.85
  const maxH = 0.7
  let nw = Math.min(maxW, Math.max(minW, d.startW + dx))
  let nh = Math.min(maxH, Math.max(minH, d.startH + dy))
  const aspect = d.box.aspect || d.startW / Math.max(d.startH, 1e-6)
  // 等比缩放，保持贴图框贴合照片比例
  if (Math.abs(dx) >= Math.abs(dy)) {
    nh = mediaHeightForWidth(nw, aspect, isSpread.value)
    nh = Math.min(maxH, Math.max(minH, nh))
    nw = Math.min(maxW, Math.max(minW, nw))
  } else {
    // 由高反推宽：spread 时 h = 2*w*PAGE_AR/a → w = h*a/(2*PAGE_AR)
    const PAGE_AR = 148 / 210
    nw = isSpread.value
      ? (nh * aspect) / (2 * PAGE_AR)
      : (nh * aspect) / PAGE_AR
    nw = Math.min(maxW, Math.max(minW, nw))
    nh = mediaHeightForWidth(nw, aspect, isSpread.value)
  }
  const box = clampMediaRect(d.box.x || 0, d.box.y || 0, nw, nh, {
    maxW: isSpread.value ? 0.55 : 0.85,
    maxH: isSpread.value ? 0.7 : 0.85
  })
  upsertMediaLayer({
    ...d.box,
    ...box,
    aspect
  })
}

function onResizeEnd() {
  resizing.value = null
  window.removeEventListener('pointermove', onResizeMove)
  window.removeEventListener('pointerup', onResizeEnd)
  window.removeEventListener('pointercancel', onResizeEnd)
}

function onDragStart(e, box) {
  if (props.tool === 'eraser') return
  if (isPinned(box)) return
  selectedId.value = box.id
  emit('text-select', {
    id: box._pageId || box.id,
    color: box.color || props.color,
    fontFamily: box.fontFamily || props.fontFamily || 'default'
  })
  const p = localNorm(e)
  dragging.value = {
    id: e.pointerId,
    box: { ...box },
    ox: p.x - (box.x || 0),
    oy: p.y - (box.y || 0)
  }
  e.currentTarget.setPointerCapture?.(e.pointerId)
  window.addEventListener('pointermove', onDragMove)
  window.addEventListener('pointerup', onDragEnd)
  window.addEventListener('pointercancel', onDragEnd)
  e.preventDefault()
}

function onDragMove(e) {
  const d = dragging.value
  if (!d || (e.pointerId != null && e.pointerId !== d.id)) return
  const p = localNorm(e)
  const isTape = d.kind === 'tape' || d.box?.type === 'tape'
  const isMedia = d.kind === 'media' || d.box?.type === 'media'
  const isTicket = d.kind === 'ticket' || d.box?.type === 'ticket'
  const w = d.box.w || (isTicket ? 0.4 : isMedia ? 0.32 : isTape ? 0.12 : 0.28)
  const h = d.box.h || (isTicket ? 0.25 : isMedia ? 0.28 : isTape ? 0.058 : 0.1)
  let nx
  let ny
  if (isTape) {
    // 按旋转后包围盒钳制，避免斜放时上下两端被页边大量裁掉
    const clamped = clampTapePosition(p.nx - d.ox, p.ny - d.oy, w, h, d.box.rot || 0)
    nx = clamped.x
    ny = clamped.y
  } else {
    // 贴图/文字必须整框在页内
    nx = Math.min(1 - w, Math.max(0, p.x - d.ox))
    ny = Math.min(1 - h, Math.max(0, p.y - d.oy))
  }
  d.box = { ...d.box, x: nx, y: ny }

  const id = d.box._pageId || d.box.id
  if (isTape) {
    upsertTapeLayer({
      ...d.box,
      id,
      x: nx,
      y: ny,
      w,
      h,
      rot: d.box.rot || 0,
      clip: d.box.clip
    })
    return
  }
  if (isTicket) {
    const box = clampMediaRect(nx, ny, w, h, {
      maxW: isSpread.value ? 0.55 : 0.92,
      maxH: isSpread.value ? 0.7 : 0.85
    })
    d.box = { ...d.box, ...box }
    ticketDragLive.value = { id, x: box.x, y: box.y }
    return
  }
  if (isMedia) {
    const box = clampMediaRect(nx, ny, w, h, {
      maxW: isSpread.value ? 0.55 : 0.92,
      maxH: isSpread.value ? 0.7 : 0.85
    })
    upsertMediaLayer({ ...d.box, id, ...box })
    return
  }
  if (isSpread.value || d.box.space === 'spread' || d.box._side === 'spread') {
    const tw = w
    const th = d.box.h || 0.1
    const tx = Math.min(1 - tw, Math.max(0, nx))
    const ty = Math.min(1 - th, Math.max(0, ny))
    upsertSpreadLayer({
      id,
      type: 'textbox',
      space: 'spread',
      x: tx,
      y: ty,
      w: tw,
      h: th,
      text: d.box.text || '',
      fontSize: d.box.fontSize || 0.035,
      fontFamily: d.box.fontFamily || props.fontFamily || 'default',
      color: d.box.color || props.color
    })
    return
  }
  const layers = clonePageLayers(hostContent.value)
  const idx = layers.findIndex((l) => l.id === id)
  if (idx < 0) return
  const th = layers[idx].h || 0.1
  const tw = layers[idx].w || w
  layers[idx] = {
    ...layers[idx],
    x: Math.min(1 - tw, Math.max(0, nx)),
    y: Math.min(1 - th, Math.max(0, ny))
  }
  emitPage(hostPageNo.value, layers)
}

function onDragEnd() {
  const d = dragging.value
  if (d && (d.kind === 'ticket' || d.box?.type === 'ticket')) {
    const id = d.box._pageId || d.box.id
    const live = ticketDragLive.value
    const x = live && live.id === id ? live.x : d.box.x
    const y = live && live.id === id ? live.y : d.box.y
    upsertTicketLayer(
      {
        ...d.box,
        id,
        x,
        y,
        w: d.box.w,
        h: d.box.h
      },
      { toFront: false, bake: false }
    )
    ticketDragLive.value = null
  }
  dragging.value = null
  window.removeEventListener('pointermove', onDragMove)
  window.removeEventListener('pointerup', onDragEnd)
  window.removeEventListener('pointercancel', onDragEnd)
}

watch(() => [props.rect.w, props.rect.h], () => syncCanvasSize(), { immediate: true })
watch(
  () => [props.leftContent, props.rightContent, props.content, props.previewStrokes],
  () => {
    if (glDrawing.value || glErasing.value) {
      redrawInk()
      return
    }
    drafting.value = null
    redrawInk()
    reloadGlAccum()
  },
  { deep: true }
)
watch(
  () => [props.leftPageNo, props.rightPageNo, props.pageNo],
  () => {
    drafting.value = null
    glDrawing.value = false
    glErasing.value = false
    nextTick(() => syncCanvasSize())
  }
)

// 切走文字工具前先 blur，把 DOM 里的字写回 layers；
// 切到画笔/橡皮时必须同步 redrawInk：纸面会 skipStroke，HTML 层晚一帧就会闪没。
watch(
  () => props.tool,
  (tool, prev) => {
    if (prev === 'text' && tool !== 'text') {
      const active = document.activeElement
      if (active && active.classList?.contains('text-body')) {
        active.blur()
      }
    }
    if (prev === 'pen' && tool !== 'pen' && glDrawing.value && glEngine.value) {
      glDrawing.value = false
      glEngine.value.cancelStroke()
    }
    redrawInk()
    if (tool === 'pen' || tool === 'eraser') {
      syncGlBrushParams(glEngine.value)
      reloadGlAccum()
    }
  }
)

watch(
  () => [props.brushId, props.penWidth, props.color],
  () => {
    syncGlBrushParams(glEngine.value)
    if (props.tool === 'text' && props.color) applyColorToSelectedTextbox(props.color)
  }
)

watch(
  () => props.fontFamily,
  (fam) => {
    if (props.tool !== 'text' || !fam) return
    if (!textboxes.value.length) return
    ensureDiaryFonts().finally(() => applyFontToAllTextboxes(fam))
  }
)

onMounted(() => {
  syncCanvasSize()
  syncFilmStock()
  ensureDiaryFonts()
  window.addEventListener('focus', syncFilmStock)
  document.addEventListener('visibilitychange', syncFilmStock)
})
onUnmounted(() => {
  window.removeEventListener('focus', syncFilmStock)
  document.removeEventListener('visibilitychange', syncFilmStock)
  erasing.value = null
  drafting.value = null
  draftingTape.value = null
  glDrawing.value = false
  glErasing.value = false
  if (glEngine.value) {
    glEngine.value.dispose()
    glEngine.value = null
  }
  onDragEnd()
  onResizeEnd()
})
</script>

<style scoped lang="scss">
.ink-layer {
  position: absolute;
  z-index: 0;
  /* 裁在日记纸面内，避免贴图拖出本子 */
  overflow: hidden;
  border-radius: 0;
  touch-action: none;
}

/* 未激活时必须让子元素也不拦截事件，否则挡翻页拖动 */
.ink-layer:not(.active),
.ink-layer:not(.active) .ink-draw,
.ink-layer:not(.active) .ink-gl,
.ink-layer:not(.active) .text-box,
.ink-layer:not(.active) .media-box,
.ink-layer:not(.active) .ticket-box {
  pointer-events: none !important;
}

.ink-layer.active {
  z-index: 6;
}

.ink-gl {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  display: block;
  pointer-events: none;
  z-index: 1;
  opacity: 0;
  /* 翻页时隐藏，纸面 bake 的 inkRaster 负责显示 */
  transition: opacity 0.05s linear;
}

.ink-gl.active {
  opacity: 1;
}

.ink-draw {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  display: block;
  touch-action: none;
  z-index: 2;
}

.tool-pen .ink-draw {
  cursor: crosshair;
}

.tool-eraser .ink-draw {
  cursor: cell;
}

.tool-text .ink-draw {
  cursor: text;
}

.tool-media .ink-draw {
  cursor: default;
}

.tool-view .ink-draw {
  cursor: default;
}

.tool-tape .ink-draw {
  cursor: crosshair;
}

.tool-ticket .ink-draw {
  cursor: default;
}

.text-box {
  position: absolute;
  z-index: 2;
  min-width: 48px;
  box-sizing: border-box;
  /* 不用纵向 flex：拖动手柄若占文档流，文字会被顶下去，
     切到查看/翻页后 canvas 按 box.y 烘焙就会「错位」 */
  pointer-events: auto;
  background: transparent;
  &.selected {
    outline: 1px dashed rgba(62, 52, 38, 0.28);
    outline-offset: 2px;
  }
}

.text-handle {
  position: absolute;
  left: 0;
  right: 0;
  top: 0;
  height: 10px;
  border-radius: 2px;
  background: rgba(62, 52, 38, 0.12);
  cursor: grab;
  z-index: 3;
  &:active { cursor: grabbing; }
}

.text-body {
  position: absolute;
  inset: 0;
  outline: none;
  white-space: pre-wrap;
  word-break: break-word;
  overflow-wrap: anywhere;
  line-height: 1.35;
  /* 与 canvas fillText 起点对齐：无额外 padding */
  padding: 0;
  margin: 0;
  overflow: auto;
  caret-color: #2b2a33;
}

.text-resize {
  position: absolute;
  right: 0;
  bottom: 0;
  width: 14px;
  height: 14px;
  border-radius: 2px;
  background:
    linear-gradient(135deg, transparent 45%, rgba(62, 52, 38, 0.45) 46%, rgba(62, 52, 38, 0.45) 54%, transparent 55%),
    linear-gradient(135deg, transparent 62%, rgba(62, 52, 38, 0.32) 63%, rgba(62, 52, 38, 0.32) 70%, transparent 71%);
  cursor: nwse-resize;
  z-index: 4;
}

.media-box {
  position: absolute;
  z-index: 10;
  box-sizing: border-box;
  padding: 0;
  /* 透明底：胶片齿孔才能透出日记纸面 */
  background: transparent;
  border-radius: 0;
  box-shadow: 1px 2px 8px rgba(20, 14, 8, 0.35);
  overflow: hidden;
  pointer-events: auto;
  user-select: none;
  transition: opacity 0.28s ease, filter 0.28s ease, box-shadow 0.28s ease;
  &.editable {
    cursor: grab;
    &:active { cursor: grabbing; }
  }
  &.inspectable {
    cursor: zoom-in;
    pointer-events: auto !important;
    &:hover {
      box-shadow: 2px 8px 18px rgba(12, 8, 4, 0.45);
      filter: brightness(1.04);
    }
  }
  &.pinned {
    cursor: default;
  }
  /* 拿起查看：页上原位完全隐去，不留半透明残影 */
  &.lifted {
    opacity: 0;
    visibility: hidden;
    box-shadow: none;
    pointer-events: none !important;
  }
  &.selected {
    outline: 1.5px dashed rgba(255, 236, 200, 0.55);
    outline-offset: 2px;
  }
  &.erasable {
    pointer-events: auto !important;
    cursor: cell;
  }
  /* 非贴图/查看/橡皮：贴图不抢其它工具操作 */
  &:not(.editable):not(.inspectable):not(.erasable) {
    pointer-events: none;
  }
}

.media-film {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  max-width: none;
  max-height: none;
}

/* 贴图框按胶片外比；contain 避免旧贴图裁掉片基；底透明让齿孔透纸 */
.media-box :deep(.film-canvas.is-thumb) {
  object-fit: contain;
  background: transparent;
}

.media-box :deep(.film-live-strip) {
  width: 100%;
  height: 100%;
  max-width: none;
  max-height: none;
}

.media-box :deep(.live-rebate) {
  flex: 0 0 11%;
  height: 11%;
  min-height: 10px;
  max-height: 28px;
}

.media-box :deep(.live-gate) {
  flex: 1 1 auto;
  min-height: 0;
  height: 0;
  width: 100%;
}

.media-box :deep(.film-slot.is-live-slot) {
  width: 100%;
  height: 100%;
  max-width: none;
  max-height: none;
}

.media-box :deep(.film-slot.is-live-slot video),
.media-box :deep(.film-slot.is-live-slot img) {
  width: 100%;
  height: 100%;
  max-width: none;
  max-height: none;
  object-fit: cover;
}

.media-box :deep(.live-edge) {
  padding: 0 6px;
  font-size: clamp(5px, 1.6vw, 9px);
  letter-spacing: 0.06em;
}

.media-el {
  display: block;
  width: 100%;
  height: 100%;
  object-fit: cover;
  object-position: center;
  border-radius: 0;
  background: #111;
  pointer-events: auto;
}

/* 简笔画贴纸：透明底 + contain，贴在纸面上 */
.media-box.sketch {
  box-shadow: none;
  overflow: visible;
  background: transparent;
}
.media-box.sketch .media-sketch,
.media-box.sketch .media-sketch-preview {
  object-fit: contain;
  background: transparent;
  filter: drop-shadow(0.5px 1px 2px rgba(40, 28, 16, 0.22));
}
.media-box.sketch .media-sketch-preview {
  filter: blur(6px) drop-shadow(0.5px 1px 2px rgba(40, 28, 16, 0.18));
}
.media-box.sketch.inspectable:hover {
  box-shadow: none;
  filter: brightness(1.03);
}

.media-el--thumb {
  position: absolute;
  inset: 0;
  filter: blur(10px) saturate(0.92);
  transform: scale(1.08);
  transform-origin: center;
  z-index: 0;
  pointer-events: none !important;
}

.media-el--full {
  position: relative;
  z-index: 1;
  opacity: 0;
  transition: opacity 0.28s ease;
  &.ready {
    opacity: 1;
  }
}

/* 无缩略图时直接显示大图，避免一直透明 */
.media-box:not(:has(.media-el--thumb)) .media-el--full {
  opacity: 1;
}

.media-box:not(.editable) .media-el {
  pointer-events: none;
}

/* 视频 live 槽仍可点控件 */
.media-box:not(.editable).video :deep(.film-slot.is-live-slot .media-el) {
  pointer-events: auto;
}

/* 火车票图层：立体阴影/厚度由 TrainTicketCard 承担 */
.ticket-box {
  position: absolute;
  z-index: 10;
  box-sizing: border-box;
  background: transparent;
  overflow: visible;
  pointer-events: auto;
  user-select: none;
  transform-origin: center center;
  transform-style: preserve-3d;
  perspective: 920px;
  perspective-origin: 35% 25%;
  &.editable {
    cursor: grab;
    &:active {
      cursor: grabbing;
    }
  }
  &.inspectable {
    cursor: pointer;
  }
  &.pinned {
    cursor: default;
  }
  &.selected {
    outline: 1.5px dashed rgba(62, 52, 38, 0.35);
    outline-offset: 6px;
  }
  &.erasable {
    cursor: cell;
  }
  &:not(.editable):not(.inspectable):not(.erasable) {
    pointer-events: none;
  }
}

.ticket-card {
  width: 100%;
  height: 100%;
  pointer-events: none;
}

.ticket-handle {
  position: absolute;
  left: 6px;
  top: 6px;
  width: 18px;
  height: 10px;
  border-radius: 3px;
  background: rgba(62, 52, 38, 0.2);
  cursor: grab;
  z-index: 2;
  &:active {
    cursor: grabbing;
  }
}

.ticket-gear {
  position: absolute;
  right: 4px;
  bottom: 4px;
  z-index: 3;
  width: 22px;
  height: 22px;
  padding: 0;
  border: none;
  border-radius: 50%;
  display: grid;
  place-items: center;
  background: rgba(32, 28, 22, 0.55);
  color: rgba(247, 242, 232, 0.95);
  cursor: pointer;
  box-shadow: 0 1px 4px rgba(0, 0, 0, 0.28);
  transition: transform 0.15s ease, background 0.15s ease;
  &:hover {
    background: rgba(32, 28, 22, 0.78);
    transform: scale(1.08);
  }
  &:active {
    transform: scale(0.96);
  }
}

.ticket-box.lifted {
  opacity: 0;
  pointer-events: none;
}

/* 美纹纸图层 */
.tape-layer {
  position: absolute;
  z-index: 10;
  pointer-events: none;
  transform-origin: center center;
  user-select: none;
  &.interactive {
    pointer-events: auto;
  }
  &.editable {
    cursor: grab;
    &:active { cursor: grabbing; }
  }
  &.selected .masking-tape-body {
    filter:
      drop-shadow(0 0 0.5px rgba(62, 52, 38, 0.55))
      drop-shadow(0 1px 1.5px rgba(40, 30, 18, 0.28));
  }
  &.drafting {
    pointer-events: none;
    opacity: 0.92;
  }
}

.masking-tape-body {
  position: absolute;
  inset: 0;
  background-color: transparent;
  background-position: center;
  background-size: 100% 100%;
  background-repeat: no-repeat;
  /* 禁止 multiply：浅色胶带乘在车票/笔画上会几乎消失，看起来像被压在下面 */
  opacity: 0.96;
  filter: drop-shadow(0 1px 1.5px rgba(40, 30, 18, 0.28));
  pointer-events: none;
}

.tape-move {
  position: absolute;
  inset: 18% 12%;
  z-index: 2;
  cursor: grab;
  &:active { cursor: grabbing; }
}

.tape-len {
  position: absolute;
  top: 50%;
  width: 12px;
  height: 12px;
  margin-top: -6px;
  border-radius: 50%;
  background: rgba(62, 52, 38, 0.72);
  border: 1.5px solid rgba(255, 248, 230, 0.9);
  z-index: 3;
  cursor: ew-resize;
  &.a { left: -6px; }
  &.b { right: -6px; }
}

.media-handle {
  position: absolute;
  left: 10%;
  right: 10%;
  top: 2px;
  height: 10px;
  border-radius: 2px;
  background: rgba(255, 236, 200, 0.22);
  cursor: grab;
  z-index: 4;
  &:active { cursor: grabbing; }
}

.media-resize {
  position: absolute;
  right: 2px;
  bottom: 2px;
  width: 14px;
  height: 14px;
  border-radius: 2px;
  background:
    linear-gradient(135deg, transparent 45%, rgba(255, 236, 200, 0.7) 46%, rgba(255, 236, 200, 0.7) 54%, transparent 55%),
    linear-gradient(135deg, transparent 62%, rgba(255, 236, 200, 0.5) 63%, rgba(255, 236, 200, 0.5) 70%, transparent 71%);
  cursor: nwse-resize;
  z-index: 4;
}
</style>

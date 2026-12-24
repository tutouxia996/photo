<template>
  <div class="quad-editor">
    <div ref="wrapRef" class="quad-stage" @wheel.prevent="onWheel">
      <canvas
        ref="canvasRef"
        class="quad-canvas"
        @pointerdown="onPointerDown"
        @pointermove="onPointerMove"
        @pointerup="onPointerUp"
        @pointercancel="onPointerUp"
      />
      <p v-if="!imageSrc" class="quad-empty">等待原图…</p>
    </div>
    <p class="quad-tip">
      <template v-if="allQuads.length > 1">
        已同时框出全部 {{ allQuads.length }} 枚；点击某框切换编辑，拖四角微调
      </template>
      <template v-else>拖动四角对齐票面边缘；倾斜拍摄时可拉成透视框再矫正</template>
    </p>
  </div>
</template>

<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { orderQuadStable } from '@/utils/stampAutoCrop'

const props = defineProps({
  imageSrc: { type: String, default: '' },
  /** 当前编辑的四角（原图像素） */
  modelValue: { type: Array, default: () => [] },
  /**
   * 同图全部框：[{ quad: [{x,y}x4], label?: string }]
   * 不传则只画 modelValue
   */
  quads: { type: Array, default: null },
  /** quads 中当前激活项下标 */
  activeIndex: { type: Number, default: 0 }
})

const emit = defineEmits(['update:modelValue', 'change', 'select'])

const wrapRef = ref(null)
const canvasRef = ref(null)
const imgEl = ref(null)
const viewQuad = ref([])
const dragIndex = ref(-1)
const scale = ref(1)
const offsetX = ref(0)
const offsetY = ref(0)
const natW = ref(0)
const natH = ref(0)
const HANDLE = 11

let redrawRaf = 0

const allQuads = computed(() => {
  if (Array.isArray(props.quads) && props.quads.length) {
    return props.quads
      .map((item, i) => ({
        quad: orderQuadStable(clonePts(item?.quad || item || [])),
        label: item?.label != null ? String(item.label) : String(i + 1)
      }))
      .filter((x) => x.quad.length === 4)
  }
  if (props.modelValue?.length === 4) {
    return [{ quad: orderQuadStable(clonePts(props.modelValue)), label: '1' }]
  }
  return []
})

const activeIdx = computed(() => {
  if (!allQuads.value.length) return 0
  const i = Number(props.activeIndex)
  if (!Number.isFinite(i) || i < 0) return 0
  return Math.min(i, allQuads.value.length - 1)
})

function clonePts(pts) {
  return (pts || []).map((p) => ({ x: Number(p.x), y: Number(p.y) }))
}

function naturalToView(p) {
  return {
    x: offsetX.value + p.x * scale.value,
    y: offsetY.value + p.y * scale.value
  }
}

function viewToNatural(x, y) {
  return {
    x: (x - offsetX.value) / scale.value,
    y: (y - offsetY.value) / scale.value
  }
}

function layout() {
  const wrap = wrapRef.value
  const canvas = canvasRef.value
  const img = imgEl.value
  if (!wrap || !canvas || !img || !img.naturalWidth) return
  const cssW = wrap.clientWidth || 480
  const cssH = wrap.clientHeight || 360
  const dpr = Math.min(2, window.devicePixelRatio || 1)
  canvas.width = Math.round(cssW * dpr)
  canvas.height = Math.round(cssH * dpr)
  canvas.style.width = cssW + 'px'
  canvas.style.height = cssH + 'px'
  const fit = Math.min(cssW / img.naturalWidth, cssH / img.naturalHeight)
  scale.value = fit
  offsetX.value = (cssW - img.naturalWidth * fit) / 2
  offsetY.value = (cssH - img.naturalHeight * fit) / 2
  natW.value = img.naturalWidth
  natH.value = img.naturalHeight
  draw()
}

function pathQuad(ctx, pts) {
  ctx.moveTo(pts[0].x, pts[0].y)
  for (let i = 1; i < pts.length; i++) ctx.lineTo(pts[i].x, pts[i].y)
  ctx.closePath()
}

function pointInQuad(vx, vy, quad) {
  const pts = quad.map(naturalToView)
  // ray casting
  let inside = false
  for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    const xi = pts[i].x
    const yi = pts[i].y
    const xj = pts[j].x
    const yj = pts[j].y
    const intersect = yi > vy !== yj > vy && vx < ((xj - xi) * (vy - yi)) / (yj - yi + 1e-9) + xi
    if (intersect) inside = !inside
  }
  return inside
}

function draw() {
  const canvas = canvasRef.value
  const img = imgEl.value
  if (!canvas || !img) return
  const dpr = Math.min(2, window.devicePixelRatio || 1)
  const ctx = canvas.getContext('2d')
  const cssW = canvas.width / dpr
  const cssH = canvas.height / dpr
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
  ctx.clearRect(0, 0, cssW, cssH)
  ctx.fillStyle = '#1c1814'
  ctx.fillRect(0, 0, cssW, cssH)

  const x0 = offsetX.value
  const y0 = offsetY.value
  const dw = natW.value * scale.value
  const dh = natH.value * scale.value
  ctx.drawImage(img, x0, y0, dw, dh)

  const list = allQuads.value
  if (!list.length) return
  const active = activeIdx.value

  function quadForIndex(i) {
    if (i === active && viewQuad.value.length === 4) return viewQuad.value
    return list[i].quad
  }

  // 轻遮罩：多枚时挖空所有框；单枚挖空当前框
  ctx.save()
  ctx.beginPath()
  ctx.rect(0, 0, cssW, cssH)
  for (let i = 0; i < list.length; i++) {
    pathQuad(ctx, quadForIndex(i).map(naturalToView))
  }
  ctx.fillStyle = list.length > 1 ? 'rgba(0,0,0,0.28)' : 'rgba(0,0,0,0.42)'
  ctx.fill('evenodd')
  ctx.restore()

  list.forEach((item, i) => {
    const pts = quadForIndex(i).map(naturalToView)
    const isActive = i === active
    ctx.beginPath()
    pathQuad(ctx, pts)
    ctx.strokeStyle = isActive ? 'rgba(255, 214, 120, 0.98)' : 'rgba(140, 200, 255, 0.75)'
    ctx.lineWidth = isActive ? 2.5 : 1.6
    ctx.setLineDash(isActive ? [] : [6, 4])
    ctx.stroke()
    ctx.setLineDash([])

    // 序号角标
    const cx = (pts[0].x + pts[1].x + pts[2].x + pts[3].x) / 4
    const cy = (pts[0].y + pts[1].y + pts[2].y + pts[3].y) / 4
    const badge = item.label || String(i + 1)
    ctx.beginPath()
    ctx.arc(cx, cy, isActive ? 12 : 10, 0, Math.PI * 2)
    ctx.fillStyle = isActive ? 'rgba(255, 214, 120, 0.95)' : 'rgba(40, 90, 140, 0.85)'
    ctx.fill()
    ctx.fillStyle = isActive ? '#3a2a10' : '#fff'
    ctx.font = `bold ${isActive ? 12 : 11}px sans-serif`
    ctx.textAlign = 'center'
    ctx.textBaseline = 'middle'
    ctx.fillText(badge, cx, cy + 0.5)
  })

  // 仅当前框画可拖把手
  const activeItem = list[active]
  if (!activeItem) return
  const activePts = quadForIndex(active).map(naturalToView)
  const labels = ['左上', '右上', '右下', '左下']
  activePts.forEach((p, i) => {
    ctx.beginPath()
    ctx.arc(p.x, p.y, HANDLE / 2, 0, Math.PI * 2)
    ctx.fillStyle = dragIndex.value === i ? '#fff3c4' : '#ffe08a'
    ctx.fill()
    ctx.strokeStyle = '#5a4010'
    ctx.lineWidth = 1.5
    ctx.stroke()
    ctx.fillStyle = 'rgba(255,255,255,0.9)'
    ctx.font = '11px sans-serif'
    ctx.textAlign = 'left'
    ctx.textBaseline = 'alphabetic'
    ctx.fillText(labels[i], p.x + 8, p.y - 8)
  })
}

function scheduleDraw() {
  if (redrawRaf) cancelAnimationFrame(redrawRaf)
  redrawRaf = requestAnimationFrame(() => {
    redrawRaf = 0
    draw()
  })
}

function hitHandle(vx, vy) {
  const base = viewQuad.value.length === 4 ? viewQuad.value : allQuads.value[activeIdx.value]?.quad
  if (!base?.length) return -1
  const pts = base.map(naturalToView)
  let best = -1
  let bestD = HANDLE + 4
  pts.forEach((p, i) => {
    const d = Math.hypot(p.x - vx, p.y - vy)
    if (d <= bestD) {
      bestD = d
      best = i
    }
  })
  return best
}

function hitQuadIndex(vx, vy) {
  // 后画的优先（面积小的往往在前，这里按列表倒序）
  for (let i = allQuads.value.length - 1; i >= 0; i--) {
    if (pointInQuad(vx, vy, allQuads.value[i].quad)) return i
  }
  return -1
}

function clampNatural(p) {
  return {
    x: Math.max(0, Math.min(natW.value, p.x)),
    y: Math.max(0, Math.min(natH.value, p.y))
  }
}

function emitQuad() {
  const ordered = orderQuadStable(clonePts(viewQuad.value))
  viewQuad.value = ordered
  emit('update:modelValue', clonePts(ordered))
  emit('change', clonePts(ordered))
}

function onPointerDown(e) {
  const canvas = canvasRef.value
  if (!canvas) return
  const rect = canvas.getBoundingClientRect()
  const vx = e.clientX - rect.left
  const vy = e.clientY - rect.top

  const handle = hitHandle(vx, vy)
  if (handle >= 0) {
    dragIndex.value = handle
    canvas.setPointerCapture(e.pointerId)
    scheduleDraw()
    return
  }

  const hit = hitQuadIndex(vx, vy)
  if (hit >= 0 && hit !== activeIdx.value) {
    emit('select', hit)
    return
  }
}

function onPointerMove(e) {
  if (dragIndex.value < 0) return
  const canvas = canvasRef.value
  const rect = canvas.getBoundingClientRect()
  const nat = clampNatural(viewToNatural(e.clientX - rect.left, e.clientY - rect.top))
  const next = clonePts(viewQuad.value)
  next[dragIndex.value] = nat
  viewQuad.value = next
  scheduleDraw()
}

function onPointerUp(e) {
  if (dragIndex.value < 0) return
  dragIndex.value = -1
  try {
    canvasRef.value?.releasePointerCapture(e.pointerId)
  } catch {
    /* ignore */
  }
  emitQuad()
  scheduleDraw()
}

function onWheel() {
  /* 预留缩放；当前以适配容器为主 */
}

async function loadImageSrc(src) {
  if (!src) {
    imgEl.value = null
    return
  }
  const img = new Image()
  img.decoding = 'async'
  await new Promise((resolve, reject) => {
    img.onload = () => resolve()
    img.onerror = () => reject(new Error('原图加载失败'))
    img.src = src
  })
  imgEl.value = img
  await nextTick()
  layout()
}

watch(
  () => props.imageSrc,
  (src) => {
    loadImageSrc(src).catch(() => {
      imgEl.value = null
    })
  },
  { immediate: true }
)

watch(
  () => props.modelValue,
  (q) => {
    if (dragIndex.value >= 0) return
    if (!q?.length) {
      viewQuad.value = []
      scheduleDraw()
      return
    }
    viewQuad.value = orderQuadStable(clonePts(q))
    scheduleDraw()
  },
  { deep: true, immediate: true }
)

watch(
  () => [props.quads, props.activeIndex],
  () => scheduleDraw(),
  { deep: true }
)

let ro
onMounted(() => {
  ro = new ResizeObserver(() => layout())
  if (wrapRef.value) ro.observe(wrapRef.value)
  window.addEventListener('resize', layout)
})

onBeforeUnmount(() => {
  if (redrawRaf) cancelAnimationFrame(redrawRaf)
  ro?.disconnect()
  window.removeEventListener('resize', layout)
})

defineExpose({ layout })
</script>

<style scoped>
.quad-editor {
  display: flex;
  flex-direction: column;
  gap: 8px;
  min-width: 0;
}
.quad-stage {
  position: relative;
  width: 100%;
  min-height: 360px;
  height: 420px;
  border-radius: 8px;
  overflow: hidden;
  background: #1c1814;
}
.quad-canvas {
  display: block;
  width: 100%;
  height: 100%;
  touch-action: none;
  cursor: crosshair;
}
.quad-empty {
  position: absolute;
  inset: 0;
  margin: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  color: rgba(255, 255, 255, 0.5);
  font-size: 13px;
  pointer-events: none;
}
.quad-tip {
  margin: 0;
  font-size: 12px;
  line-height: 1.45;
  color: rgba(44, 36, 28, 0.55);
}
@media (max-width: 900px) {
  .quad-stage {
    min-height: 280px;
    height: 320px;
  }
}
</style>

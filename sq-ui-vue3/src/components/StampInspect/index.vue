<template>
  <Teleport to="body">
    <div
      v-if="stamp"
      ref="rootRef"
      class="stamp-inspect"
      :class="{ ready, uv: uvOn }"
      tabindex="-1"
      role="dialog"
      aria-label="查看邮票"
      @keydown.esc.prevent="close"
    >
      <div class="si-veil" @click="close" />
      <div ref="viewportRef" class="si-viewport" :class="{ lifting }" @click.stop />
      <button
        v-if="hasPin"
        type="button"
        class="si-uv"
        :class="{ on: uvOn }"
        @click.stop="toggleUv"
      >
        {{ uvOn ? '关闭紫外灯' : '紫外灯' }}
      </button>
      <div class="si-chrome" aria-hidden="true">
        <span>{{ chromeHint }}</span>
        <span class="dot">·</span>
        <span>滚轮放大</span>
        <span class="dot">·</span>
        <span>点击空白放回</span>
        <span class="dot">·</span>
        <span>Esc</span>
      </div>
    </div>
  </Teleport>
</template>

<script setup>
import { computed, nextTick, onUnmounted, reactive, ref, watch } from 'vue'
import {
  animate,
  bindEvents,
  createStampState,
  disposeStampCard,
  initStampCard,
  paintStampFaces,
  setStampUvMode,
  updateZoom
} from '@/utils/stampCard3d'
import { isExternal } from '@/utils/validate'

const props = defineProps({
  stamp: { type: Object, default: null }
})
const emit = defineEmits(['close'])

const rootRef = ref(null)
const viewportRef = ref(null)
const ready = ref(false)
const lifting = ref(true)
const uvOn = ref(false)

const config = reactive({
  autoRotate: false,
  rotationSpeed: 0.45,
  zoom: 1
})

let state = null
let unbind = null
let closeTimer = 0
let openRaf = 0
let paintGen = 0
let facesCache = null

const hasPin = computed(
  () => props.stamp?.fxPin === '1' || props.stamp?.fxPin === 1
)

const materialOpts = computed(() => ({
  gloss: props.stamp?.fxGloss === '1' || props.stamp?.fxGloss === 1,
  emboss: props.stamp?.fxEmboss === '1' || props.stamp?.fxEmboss === 1,
  pin: hasPin.value,
  pinCfg: props.stamp?.fxPinCfg
}))

const chromeHint = computed(() => {
  if (uvOn.value) return '紫外灯下斜向微孔更明显'
  const m = materialOpts.value
  if (m.pin) return '拖动旋转看微孔 · 可开紫外灯'
  if (m.gloss || m.emboss) return '拖动旋转查看材质'
  return '拖动旋转看背面'
})

function mediaUrl(path) {
  if (!path) return ''
  if (isExternal(path) || path.startsWith('blob:') || path.startsWith('data:')) return path
  return import.meta.env.VITE_APP_BASE_API + path
}

function updateConfig(partial) {
  Object.assign(config, partial)
  if (partial.zoom != null && state) updateZoom(state, partial.zoom)
}

function teardown() {
  unbind?.()
  unbind = null
  if (state && viewportRef.value) {
    disposeStampCard(viewportRef.value, state)
  }
  state = null
}

async function ensureFaces() {
  if (facesCache) return facesCache
  facesCache = await paintStampFaces(mediaUrl(props.stamp.imageUrl), {
    title: props.stamp.title,
    catalogNo: props.stamp.catalogNo,
    issueYear: props.stamp.issueYear,
    setTitle: props.stamp.setTitle,
    sortInSet: props.stamp.sortInSet,
    remark: props.stamp.remark
  })
  return facesCache
}

async function setup() {
  teardown()
  if (!props.stamp?.imageUrl || !viewportRef.value) return
  const my = ++paintGen
  let faces
  try {
    faces = await ensureFaces()
  } catch (e) {
    return
  }
  if (my !== paintGen) return

  await nextTick()
  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))
  const el = viewportRef.value
  if (!el || el.clientWidth < 8) return

  state = createStampState()
  config.zoom = 1
  const ok = initStampCard(el, faces.front, faces.back, state, config, materialOpts.value)
  if (!ok) {
    state = null
    return
  }
  if (state.cardGroup) {
    state.cardGroup.rotation.x = state.targetRotation.x
    state.cardGroup.rotation.y = state.targetRotation.y
  }
  if (uvOn.value && hasPin.value) setStampUvMode(state, true)
  unbind = bindEvents(el, state, config, updateConfig)
  animate(state, config)
}

function toggleUv() {
  if (!hasPin.value || !state) return
  uvOn.value = !uvOn.value
  setStampUvMode(state, uvOn.value)
}

function close() {
  lifting.value = true
  ready.value = false
  uvOn.value = false
  window.clearTimeout(closeTimer)
  closeTimer = window.setTimeout(() => {
    teardown()
    facesCache = null
    emit('close')
  }, 300)
}

watch(
  () => props.stamp,
  async (v) => {
    window.cancelAnimationFrame(openRaf)
    window.clearTimeout(closeTimer)
    teardown()
    facesCache = null
    ready.value = false
    lifting.value = true
    uvOn.value = false
    if (!v) return
    await nextTick()
    rootRef.value?.focus?.({ preventScroll: true })
    openRaf = requestAnimationFrame(() => {
      ready.value = true
      openRaf = requestAnimationFrame(async () => {
        lifting.value = false
        await setup()
      })
    })
  },
  { immediate: true }
)

onUnmounted(() => {
  window.cancelAnimationFrame(openRaf)
  window.clearTimeout(closeTimer)
  teardown()
  facesCache = null
})
</script>

<style scoped lang="scss">
.stamp-inspect {
  position: fixed;
  inset: 0;
  z-index: 4000;
  outline: none;
}
.si-veil {
  position: absolute;
  inset: 0;
  background: rgba(28, 22, 16, 0);
  transition: background 0.35s ease;
}
.stamp-inspect.ready .si-veil {
  background: rgba(28, 22, 16, 0.58);
}
.stamp-inspect.ready.uv .si-veil {
  background: rgba(8, 4, 18, 0.78);
}
.si-viewport {
  position: absolute;
  inset: 36px 20px 72px;
  cursor: grab;
  touch-action: none;
  opacity: 1;
  transition: transform 0.42s cubic-bezier(0.22, 0.61, 0.24, 1), opacity 0.35s ease;
  will-change: transform, opacity;
  &:active {
    cursor: grabbing;
  }
  :deep(canvas) {
    display: block;
    width: 100% !important;
    height: 100% !important;
  }
  &.lifting {
    opacity: 0;
    transform: scale(0.92);
  }
}
.stamp-inspect:not(.ready) .si-viewport {
  opacity: 0;
}
.si-uv {
  position: absolute;
  left: 50%;
  bottom: 64px;
  transform: translateX(-50%);
  z-index: 2;
  border: 1px solid rgba(180, 160, 255, 0.35);
  border-radius: 999px;
  padding: 7px 16px;
  background: rgba(24, 16, 40, 0.72);
  color: rgba(230, 220, 255, 0.92);
  font-size: 12px;
  letter-spacing: 0.06em;
  cursor: pointer;
  opacity: 0;
  transition: opacity 0.3s ease, background 0.2s ease, border-color 0.2s ease;
  pointer-events: auto;
}
.stamp-inspect.ready .si-uv {
  opacity: 1;
}
.si-uv.on {
  background: rgba(88, 48, 180, 0.85);
  border-color: rgba(190, 170, 255, 0.7);
  color: #f4f0ff;
  box-shadow: 0 0 18px rgba(120, 80, 255, 0.45);
}
.si-chrome {
  position: absolute;
  left: 50%;
  bottom: 24px;
  transform: translateX(-50%);
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 8px 14px;
  border-radius: 999px;
  background: rgba(20, 16, 12, 0.55);
  color: rgba(247, 242, 232, 0.82);
  font-size: 12px;
  letter-spacing: 0.04em;
  opacity: 0;
  transition: opacity 0.3s ease;
  pointer-events: none;
  white-space: nowrap;
  max-width: 92vw;
  overflow: hidden;
  text-overflow: ellipsis;
}
.stamp-inspect.ready .si-chrome {
  opacity: 1;
}
.stamp-inspect.uv .si-chrome {
  background: rgba(18, 10, 32, 0.7);
  color: rgba(230, 220, 255, 0.88);
}
.dot {
  opacity: 0.45;
}
</style>

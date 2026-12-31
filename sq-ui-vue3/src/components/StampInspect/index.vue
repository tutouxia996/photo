<template>
  <Teleport to="body">
    <div
      v-if="stamp"
      ref="rootRef"
      class="stamp-inspect"
      :class="{ ready }"
      tabindex="-1"
      role="dialog"
      aria-label="查看邮票"
      @keydown.esc.prevent="close"
    >
      <div class="si-veil" @click="close" />
      <div ref="viewportRef" class="si-viewport" :class="{ lifting }" @click.stop />
      <div class="si-chrome" aria-hidden="true">
        <span>拖动旋转看背面</span>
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
import { nextTick, onUnmounted, reactive, ref, watch } from 'vue'
import {
  animate,
  bindEvents,
  createStampState,
  disposeStampCard,
  initStampCard,
  paintStampFaces,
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

async function setup() {
  teardown()
  if (!props.stamp?.imageUrl || !viewportRef.value) return
  const my = ++paintGen
  let faces
  try {
    faces = await paintStampFaces(mediaUrl(props.stamp.imageUrl), {
      title: props.stamp.title,
      catalogNo: props.stamp.catalogNo,
      issueYear: props.stamp.issueYear,
      setTitle: props.stamp.setTitle,
      sortInSet: props.stamp.sortInSet,
      remark: props.stamp.remark
    })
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
  const ok = initStampCard(el, faces.front, faces.back, state, config)
  if (!ok) {
    state = null
    return
  }
  if (state.cardGroup) {
    state.cardGroup.rotation.x = state.targetRotation.x
    state.cardGroup.rotation.y = state.targetRotation.y
  }
  unbind = bindEvents(el, state, config, updateConfig)
  animate(state, config)
}

function close() {
  lifting.value = true
  ready.value = false
  window.clearTimeout(closeTimer)
  closeTimer = window.setTimeout(() => {
    teardown()
    emit('close')
  }, 300)
}

watch(
  () => props.stamp,
  async (v) => {
    window.cancelAnimationFrame(openRaf)
    window.clearTimeout(closeTimer)
    teardown()
    ready.value = false
    lifting.value = true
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
.si-viewport {
  position: absolute;
  inset: 36px 20px 68px;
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
.si-chrome {
  position: absolute;
  left: 50%;
  bottom: 28px;
  transform: translateX(-50%);
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 8px 14px;
  border-radius: 999px;
  background: rgba(20, 16, 12, 0.62);
  color: rgba(247, 242, 232, 0.88);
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
.dot {
  opacity: 0.45;
}
</style>

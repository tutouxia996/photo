<template>
  <div
    ref="hostRef"
    class="splat-ply-host"
    :class="{ 'is-fullscreen': isFullscreen }"
  >
    <div v-if="loading" class="splat-ply-mask">正在加载 3D…</div>
    <div v-if="error" class="splat-ply-mask error">{{ error }}</div>

    <div v-if="ready && !error" class="splat-ply-toolbar" @pointerdown.stop>
      <button type="button" class="splat-tool-btn" title="回正视角" @click="resetView">
        <el-icon :size="16"><Aim /></el-icon>
        <span>回正</span>
      </button>
      <button type="button" class="splat-tool-btn" :title="isFullscreen ? '退出全屏' : '全屏查看'" @click="toggleFullscreen">
        <el-icon :size="16">
          <Close v-if="isFullscreen" />
          <FullScreen v-else />
        </el-icon>
        <span>{{ isFullscreen ? '退出' : '全屏' }}</span>
      </button>
    </div>

    <div v-if="ready && !error && !isFullscreen" class="splat-ply-hint">
      左键旋转 · 右键平移 · 滚轮缩放
    </div>
  </div>
</template>

<script setup>
import { nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { Aim, Close, FullScreen } from '@element-plus/icons-vue'
import { fetchSplatPlyBlob } from '@/api/photos/photo'

const props = defineProps({
  photoId: {
    type: [Number, String],
    default: null
  }
})

const hostRef = ref(null)
const loading = ref(false)
const error = ref('')
const ready = ref(false)
const isFullscreen = ref(false)

let viewer = null
let objectUrl = null
let mountToken = 0
let homePose = null

function cleanup() {
  if (viewer) {
    try {
      viewer.dispose()
    } catch (_) {
      /* ignore */
    }
    viewer = null
  }
  if (objectUrl) {
    URL.revokeObjectURL(objectUrl)
    objectUrl = null
  }
  ready.value = false
  homePose = null
}

/** 锁定绕模型中心旋转，避免点击浮点把焦点拽到镜头前造成「原地转」 */
function tuneOrbitControls(v, radius) {
  const controls = v?.controls
  if (!controls) return

  controls.rotateSpeed = 1.2
  controls.panSpeed = 1.15
  controls.zoomSpeed = 1.25
  controls.enableDamping = true
  controls.dampingFactor = 0.08
  controls.screenSpacePanning = true
  controls.minPolarAngle = 0.02
  controls.maxPolarAngle = Math.PI - 0.02
  controls.minDistance = Math.max(0.08, radius * 0.04)
  controls.maxDistance = Math.max(40, radius * 50)

  // 关闭库自带「单击改焦点」——放大后点到近处噪点就会原地转
  try {
    v.checkForFocalPointChange = function () {}
    v.onMouseClick = function () {}
  } catch (_) {
    /* ignore */
  }
}

function computeSceneCenter(box) {
  const cx = (box.min.x + box.max.x) / 2
  const cy = (box.min.y + box.max.y) / 2
  const cz = (box.min.z + box.max.z) / 2
  const dx = Math.max(1e-3, box.max.x - box.min.x)
  const dy = Math.max(1e-3, box.max.y - box.min.y)
  const dz = Math.max(1e-3, box.max.z - box.min.z)
  // 与 scene rotation 180°@X 一致
  return {
    x: cx,
    y: -cy,
    z: -cz,
    radius: Math.max(dx, dy, dz) * 1.6
  }
}

function applyHomePose(v, pose) {
  if (!v || !pose) return
  if (v.camera) {
    v.camera.position.set(pose.px, pose.py, pose.pz)
    v.camera.up.set(0, 1, 0)
    v.camera.near = pose.near
    v.camera.far = pose.far
    v.camera.updateProjectionMatrix()
    v.camera.lookAt(pose.tx, pose.ty, pose.tz)
  }
  if (v.controls) {
    v.controls.target.set(pose.tx, pose.ty, pose.tz)
    if (typeof v.controls.saveState === 'function') {
      v.controls.saveState()
    }
    if (typeof v.controls.update === 'function') {
      v.controls.update()
    }
  }
  if (typeof v.forceRenderNextFrame === 'function') {
    v.forceRenderNextFrame()
  }
}

function frameCameraToScene(v) {
  try {
    const box = v?.splatMesh?.boundingBox
    if (!box || (typeof box.isEmpty === 'function' && box.isEmpty())) return
    const center = computeSceneCenter(box)
    const pose = {
      tx: center.x,
      ty: center.y,
      tz: center.z,
      px: center.x + center.radius * 0.35,
      py: center.y + center.radius * 0.45,
      pz: center.z + center.radius,
      near: Math.max(0.05, center.radius / 200),
      far: Math.max(5000, center.radius * 50)
    }
    homePose = pose
    tuneOrbitControls(v, center.radius)
    applyHomePose(v, pose)
  } catch (_) {
    /* ignore framing errors */
  }
}

function forceViewerResize(v) {
  try {
    const el = hostRef.value
    if (!el || !v?.renderer) return
    const w = Math.max(1, el.clientWidth)
    const h = Math.max(1, el.clientHeight)
    v.renderer.setSize(w, h, false)
    if (v.camera && v.camera.isPerspectiveCamera) {
      v.camera.aspect = w / h
      v.camera.updateProjectionMatrix()
    }
    if (typeof v.forceRenderNextFrame === 'function') v.forceRenderNextFrame()
  } catch (_) {
    /* ignore */
  }
}

function resetView() {
  if (!viewer || !homePose) return
  applyHomePose(viewer, homePose)
}

async function toggleFullscreen() {
  const el = hostRef.value
  if (!el) return
  try {
    if (!document.fullscreenElement) {
      await el.requestFullscreen()
    } else {
      await document.exitFullscreen()
    }
  } catch (e) {
    console.warn('[SplatPlyViewer] fullscreen failed', e)
  }
}

function onFullscreenChange() {
  isFullscreen.value = document.fullscreenElement === hostRef.value
  nextTick(() => {
    if (viewer) {
      forceViewerResize(viewer)
      if (typeof viewer.forceRenderNextFrame === 'function') {
        viewer.forceRenderNextFrame()
      }
    }
  })
}

async function waitForHost(maxTries = 30) {
  for (let i = 0; i < maxTries; i++) {
    await nextTick()
    const el = hostRef.value
    if (el && el.clientWidth > 8 && el.clientHeight > 8) return el
    await new Promise((r) => setTimeout(r, 50))
  }
  return hostRef.value
}

async function mount(photoId) {
  const token = ++mountToken
  cleanup()
  error.value = ''
  if (!photoId) return

  const host = await waitForHost()
  if (token !== mountToken) return
  if (!host) {
    error.value = '3D 容器未就绪'
    return
  }

  loading.value = true
  try {
    const blob = await fetchSplatPlyBlob(photoId)
    if (token !== mountToken) return
    if (!(blob instanceof Blob)) {
      throw new Error('PLY 响应无效')
    }
    const magic = await blob.slice(0, 4).text()
    if (!magic.startsWith('ply')) {
      throw new Error('未拿到有效 PLY（请重新登录后再打开）')
    }

    const file = new File([blob], 'point_cloud.ply', { type: 'application/octet-stream' })
    objectUrl = URL.createObjectURL(file)

    const GaussianSplats3D = await import('@mkkellogg/gaussian-splats-3d')
    if (token !== mountToken || !hostRef.value) return

    viewer = new GaussianSplats3D.Viewer({
      rootElement: hostRef.value,
      sharedMemoryForWorkers: false,
      gpuAcceleratedSort: false,
      antialiased: true,
      sphericalHarmonicsDegree: 0,
      cameraUp: [0, 1, 0],
      initialCameraPosition: [4, 8, 28],
      initialCameraLookAt: [4, 0, 3],
      sceneRevealMode: GaussianSplats3D.SceneRevealMode.Instant
    })

    await viewer.addSplatScene(objectUrl, {
      showLoadingUI: false,
      progressiveLoad: false,
      format: GaussianSplats3D.SceneFormat.Ply,
      splatAlphaRemovalThreshold: 8,
      rotation: [1, 0, 0, 0]
    })
    if (token !== mountToken) return

    frameCameraToScene(viewer)
    forceViewerResize(viewer)
    viewer.start()
    ready.value = true

    setTimeout(() => {
      if (token === mountToken && viewer) {
        forceViewerResize(viewer)
        frameCameraToScene(viewer)
      }
    }, 200)
  } catch (e) {
    if (token !== mountToken) return
    console.error('[SplatPlyViewer]', e)
    error.value = e?.message || '加载 3D 失败'
  } finally {
    if (token === mountToken) loading.value = false
  }
}

onMounted(() => {
  document.addEventListener('fullscreenchange', onFullscreenChange)
  if (props.photoId) mount(props.photoId)
})

watch(
  () => props.photoId,
  (id, prev) => {
    if (id && id !== prev) mount(id)
  }
)

onBeforeUnmount(() => {
  document.removeEventListener('fullscreenchange', onFullscreenChange)
  if (document.fullscreenElement === hostRef.value) {
    document.exitFullscreen().catch(() => {})
  }
  mountToken += 1
  cleanup()
})
</script>

<style scoped>
.splat-ply-host {
  position: relative;
  width: 100%;
  height: 100%;
  min-height: 420px;
  background: #121212;
  overflow: hidden;
  border-radius: 8px;
}
.splat-ply-host.is-fullscreen {
  border-radius: 0;
  background: #000;
}
.splat-ply-host :deep(canvas) {
  display: block;
  width: 100% !important;
  height: 100% !important;
  touch-action: none;
}
.splat-ply-mask {
  position: absolute;
  inset: 0;
  z-index: 2;
  display: flex;
  align-items: center;
  justify-content: center;
  color: #f2f2f2;
  font-size: 14px;
  background: rgba(0, 0, 0, 0.45);
  pointer-events: none;
}
.splat-ply-mask.error {
  color: #ffb4b4;
  pointer-events: auto;
}
.splat-ply-toolbar {
  position: absolute;
  top: 12px;
  right: 12px;
  z-index: 5;
  display: flex;
  gap: 8px;
}
.splat-tool-btn {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 34px;
  padding: 0 12px;
  border: 1px solid rgba(255, 255, 255, 0.18);
  border-radius: 8px;
  background: rgba(20, 20, 20, 0.72);
  color: #f5f5f5;
  font-size: 13px;
  cursor: pointer;
  backdrop-filter: blur(8px);
  transition: background 0.15s ease, border-color 0.15s ease;
}
.splat-tool-btn:hover {
  background: rgba(40, 40, 40, 0.88);
  border-color: rgba(255, 255, 255, 0.32);
}
.splat-ply-hint {
  position: absolute;
  left: 12px;
  bottom: 10px;
  z-index: 4;
  padding: 4px 10px;
  border-radius: 6px;
  background: rgba(0, 0, 0, 0.45);
  color: rgba(255, 255, 255, 0.72);
  font-size: 12px;
  pointer-events: none;
}
</style>

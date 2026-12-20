<template>
  <!-- 外壳放工具条；host 只挂 Viewer canvas，避免按钮被盖住 -->
  <div
    ref="shellRef"
    class="splat-ply-shell"
    :class="{ 'is-fullscreen': isFullscreen, 'is-walk': viewMode === 'walk' }"
  >
    <div ref="hostRef" class="splat-ply-host"></div>

    <div v-if="loading" class="splat-ply-mask">正在加载 3D…</div>
    <div v-if="error" class="splat-ply-mask error">{{ error }}</div>

    <div v-if="ready && !error" class="splat-ply-toolbar" @pointerdown.stop @pointerup.stop @click.stop>
      <button
        type="button"
        class="splat-tool-btn"
        :class="{ active: viewMode === 'orbit' }"
        title="轨道观察（绕模型转）"
        @pointerdown.stop.prevent="setViewMode('orbit')"
      >
        <span>轨道</span>
      </button>
      <button
        type="button"
        class="splat-tool-btn"
        :class="{ active: viewMode === 'walk' }"
        title="第一人称漫游（WASD 走动）"
        @pointerdown.stop.prevent="setViewMode('walk')"
      >
        <span>漫游</span>
      </button>
      <button type="button" class="splat-tool-btn" title="回正视角" @pointerdown.stop.prevent="resetView">
        <el-icon :size="16"><Aim /></el-icon>
        <span>回正</span>
      </button>
      <button
        type="button"
        class="splat-tool-btn"
        :title="isFullscreen ? '退出全屏' : '全屏查看'"
        @pointerdown.stop.prevent="toggleFullscreen"
      >
        <el-icon :size="16">
          <Close v-if="isFullscreen" />
          <FullScreen v-else />
        </el-icon>
        <span>{{ isFullscreen ? '退出' : '全屏' }}</span>
      </button>
    </div>

    <div v-if="ready && !error" class="splat-ply-tune" @pointerdown.stop @pointerup.stop @click.stop>
      <label class="splat-tune-row" title="屏幕空间点大小">
        <span>点大小</span>
        <input
          v-model.number="splatScale"
          type="range"
          min="0.35"
          max="1.6"
          step="0.05"
          @input="applySplatScale"
        />
      </label>
      <label class="splat-tune-row" title="提高可去掉更多半透明噪点（会短暂重新加载）">
        <span>净度</span>
        <select v-model.number="alphaCut" @change="onAlphaCutChange">
          <option :value="5">低</option>
          <option :value="8">默认</option>
          <option :value="16">中</option>
          <option :value="32">高</option>
          <option :value="48">很强</option>
        </select>
      </label>
    </div>

    <div v-if="ready && !error && viewMode === 'walk' && !pointerLocked" class="splat-ply-crosshair" aria-hidden="true" />

    <div v-if="ready && !error" class="splat-ply-hint">
      <template v-if="viewMode === 'orbit'">左键绕物体旋转 · 右键平移 · 滚轮缩放 · 回正重置</template>
      <template v-else-if="pointerLocked">WASD 移动 · 鼠标转向 · 空格上升 · Ctrl 下降 · Shift 加速 · ESC 解锁</template>
      <template v-else>点击画面锁定鼠标 · WASD 移动 · 空格/Ctrl 升降 · Shift 加速</template>
    </div>
  </div>
</template>

<script setup>
import { nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import * as THREE from 'three'
import { Aim, Close, FullScreen } from '@element-plus/icons-vue'
import { fetchSplatPlyBlob } from '@/api/photos/photo'

const props = defineProps({
  photoId: {
    type: [Number, String],
    default: null
  }
})

const shellRef = ref(null)
const hostRef = ref(null)
const loading = ref(false)
const error = ref('')
const ready = ref(false)
const isFullscreen = ref(false)
/** @type {import('vue').Ref<'orbit' | 'walk'>} */
const viewMode = ref('orbit')
const pointerLocked = ref(false)
const splatScale = ref(1)
const alphaCut = ref(8)

let viewer = null
let objectUrl = null
let mountToken = 0
let homePose = null
let sceneRadius = 10
let walkBounds = null
/** 轨道旋转始终围绕的物体中心（世界坐标） */
let orbitPivot = null
/** @type {THREE.Group | null} */
let helperRoot = null
/** @type {((e: PointerEvent) => void) | null} */
let orbitPointerDown = null
/** @type {((e: PointerEvent) => void) | null} */
let orbitPointerUp = null
/** @type {((e: Event) => void) | null} */
let orbitContextMenu = null
/** 当前按下的鼠标键：0 左旋 / 1 中键 / 2 右移 */
const orbitButtonsDown = new Set()

/** @type {Function | null} */
let orbitUpdateOriginal = null
/** OrbitControls 原始 update（未包距离自适应） */
let orbitBaseUpdate = null
let orbitRefDistance = 8
const pressedKeys = new Set()
let walkYaw = 0
let walkPitch = 0
let walkLastTs = 0
let lookDragging = false
let lookLastX = 0
let lookLastY = 0

const MOVE_BASE = 1.8
const LOOK_SENS = 0.0022
const STUDIO_BG = 0x0b0d12

function cleanupWalkListeners() {
  window.removeEventListener('keydown', onWalkKeyDown)
  window.removeEventListener('keyup', onWalkKeyUp)
  document.removeEventListener('pointerlockchange', onPointerLockChange)
  const canvas = viewer?.renderer?.domElement
  if (canvas) {
    canvas.removeEventListener('click', onWalkCanvasClick)
    canvas.removeEventListener('pointerdown', onWalkPointerDown)
    canvas.removeEventListener('pointermove', onWalkPointerMove)
    canvas.removeEventListener('pointerup', onWalkPointerUp)
    canvas.removeEventListener('pointercancel', onWalkPointerUp)
    canvas.removeEventListener('lostpointercapture', onWalkPointerUp)
  }
  if (document.pointerLockElement) {
    document.exitPointerLock?.()
  }
  pressedKeys.clear()
  lookDragging = false
  pointerLocked.value = false
}

function restoreOrbitUpdate() {
  const controls = viewer?.controls
  if (controls && orbitUpdateOriginal) {
    controls.update = orbitUpdateOriginal
    orbitUpdateOriginal = null
  }
}

function restoreOrbitBaseUpdate() {
  const controls = viewer?.controls
  if (controls && orbitBaseUpdate) {
    controls.update = orbitBaseUpdate
  }
  orbitBaseUpdate = null
  orbitUpdateOriginal = null
}

function removeStudioHelpers() {
  if (!helperRoot) return
  try {
    viewer?.threeScene?.remove(helperRoot)
  } catch (_) {
    /* ignore */
  }
  helperRoot.traverse((obj) => {
    if (obj.geometry) obj.geometry.dispose?.()
    if (obj.material) {
      if (Array.isArray(obj.material)) obj.material.forEach((m) => m.dispose?.())
      else obj.material.dispose?.()
    }
  })
  helperRoot = null
}

/** OOOSplat 风格：深蓝网格地面 + RGB 坐标轴 */
function setupStudioHelpers(v, center) {
  removeStudioHelpers()
  const scene = v?.threeScene
  if (!scene || !center) return

  const floorY = center.y - Math.max(0.02, center.radius * 0.08)
  const size = Math.max(12, center.radius * 8)
  const divisions = Math.min(80, Math.max(24, Math.round(size)))

  helperRoot = new THREE.Group()
  helperRoot.name = 'studioHelpers'

  const grid = new THREE.GridHelper(size, divisions, 0x4a7ab0, 0x243a58)
  grid.position.set(center.x, floorY, center.z)
  grid.renderOrder = -2
  if (Array.isArray(grid.material)) {
    grid.material.forEach((m) => {
      m.transparent = true
      m.opacity = 0.85
      m.depthWrite = false
    })
  } else if (grid.material) {
    grid.material.transparent = true
    grid.material.opacity = 0.85
    grid.material.depthWrite = false
  }
  helperRoot.add(grid)

  // 次级更密网格，增强透视感
  const gridFine = new THREE.GridHelper(size * 0.5, Math.max(10, Math.round(divisions / 2)), 0x2f4f73, 0x1a2d45)
  gridFine.position.set(center.x, floorY + 0.001, center.z)
  gridFine.renderOrder = -1
  if (Array.isArray(gridFine.material)) {
    gridFine.material.forEach((m) => {
      m.transparent = true
      m.opacity = 0.35
      m.depthWrite = false
    })
  }
  helperRoot.add(gridFine)

  // 坐标轴放在模型中心，类似预览里的变换手柄位置
  const axesLen = Math.max(0.6, center.radius * 0.38)
  const axes = new THREE.AxesHelper(axesLen)
  axes.position.set(center.x, center.y, center.z)
  axes.renderOrder = 2
  helperRoot.add(axes)

  scene.add(helperRoot)

  try {
    if (v.renderer) {
      v.renderer.setClearColor(STUDIO_BG, 1)
      if (v.renderer.domElement) {
        v.renderer.domElement.style.background = '#0b0d12'
      }
    }
  } catch (_) {
    /* ignore */
  }
}

function detachOrbitCursorHandlers() {
  const canvas = viewer?.renderer?.domElement
  if (canvas && orbitPointerDown) {
    canvas.removeEventListener('pointerdown', orbitPointerDown)
    canvas.removeEventListener('pointerup', orbitPointerUp)
    canvas.removeEventListener('pointercancel', orbitPointerUp)
    canvas.removeEventListener('pointerleave', orbitPointerUp)
  }
  if (canvas && orbitContextMenu) {
    canvas.removeEventListener('contextmenu', orbitContextMenu)
  }
  orbitPointerDown = null
  orbitPointerUp = null
  orbitContextMenu = null
  orbitButtonsDown.clear()
}

function attachOrbitCursorHandlers() {
  detachOrbitCursorHandlers()
  const canvas = viewer?.renderer?.domElement
  if (!canvas) return
  canvas.style.cursor = 'grab'
  orbitContextMenu = (e) => {
    e.preventDefault()
  }
  orbitPointerDown = (e) => {
    if (viewMode.value !== 'orbit') return
    orbitButtonsDown.add(e.button)
    canvas.style.cursor = e.button === 2 || e.button === 1 ? 'move' : 'grabbing'
  }
  orbitPointerUp = (e) => {
    const wasPanning = orbitButtonsDown.has(2)
    if (e.type === 'pointerleave' || e.type === 'pointercancel') {
      orbitButtonsDown.clear()
    } else {
      orbitButtonsDown.delete(e.button)
    }
    // 右键平移结束后，把当前观察点记为新的旋转中心，左键不再弹回初始物体中心
    if (wasPanning && (e.button === 2 || e.type === 'pointerleave' || e.type === 'pointercancel')) {
      rememberOrbitPivotFromTarget(viewer?.controls)
    }
    if (viewMode.value !== 'orbit') return
    canvas.style.cursor = orbitButtonsDown.size ? 'move' : 'grab'
  }
  canvas.addEventListener('pointerdown', orbitPointerDown)
  canvas.addEventListener('pointerup', orbitPointerUp)
  canvas.addEventListener('pointercancel', orbitPointerUp)
  canvas.addEventListener('pointerleave', orbitPointerUp)
  canvas.addEventListener('contextmenu', orbitContextMenu)
}

function cleanup() {
  cleanupWalkListeners()
  detachOrbitCursorHandlers()
  restoreOrbitBaseUpdate()
  removeStudioHelpers()
  if (viewer?.controls) {
    try {
      viewer.controls.enabled = true
    } catch (_) {
      /* ignore */
    }
  }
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
  orbitPivot = null
  walkBounds = null
  viewMode.value = 'orbit'
  splatScale.value = 1
}

function applySplatScale() {
  try {
    const mesh = viewer?.splatMesh || viewer?.getSplatMesh?.()
    const scale = Math.max(0.2, Math.min(2.5, Number(splatScale.value) || 1))
    if (mesh && typeof mesh.setSplatScale === 'function') {
      mesh.setSplatScale(scale)
      viewer?.forceRenderNextFrame?.()
    }
  } catch (_) {
    /* ignore */
  }
}

function onAlphaCutChange() {
  if (!props.photoId || loading.value) return
  mount(props.photoId)
}

function clearOrbitInertia(controls) {
  if (!controls) return
  try {
    controls.clearDampedRotation?.()
    controls.clearDampedPan?.()
  } catch (_) {
    /* ignore */
  }
}

/**
 * 左键绕当前焦点旋转，右键平移焦点；平移后左键不再弹回初始物体中心。
 * 靠近时按距离提速缩放/平移。
 */
function tuneOrbitControls(v, radius) {
  const controls = v?.controls
  if (!controls) return

  orbitRefDistance = Math.max(0.35, radius * 0.7)
  controls.enableDamping = true
  controls.dampingFactor = 0.1
  controls.screenSpacePanning = true
  controls.enablePan = true
  controls.enableRotate = true
  controls.enableZoom = true
  controls.minPolarAngle = 0.02
  controls.maxPolarAngle = Math.PI - 0.02
  controls.minDistance = Math.max(0.005, radius * 0.002)
  controls.maxDistance = Math.max(80, radius * 80)
  controls.rotateSpeed = 0.85
  controls.panSpeed = 1.25
  controls.zoomSpeed = 1.35
  // 明确键位：左旋 / 中滚轮推拉 / 右平移
  try {
    const MOUSE = THREE.MOUSE
    if (MOUSE) {
      controls.mouseButtons = {
        LEFT: MOUSE.ROTATE,
        MIDDLE: MOUSE.DOLLY,
        RIGHT: MOUSE.PAN
      }
    }
  } catch (_) {
    /* ignore */
  }
  try {
    controls.zoomToCursor = false
  } catch (_) {
    /* ignore */
  }

  try {
    v.checkForFocalPointChange = function () {}
    v.onMouseClick = function () {}
  } catch (_) {
    /* ignore */
  }

  // 仅首次构图时对准物体中心；之后完全交给 OrbitControls
  snapOrbitTargetToPivot(controls)
  installOrbitDistanceAdapt(controls)
  attachOrbitCursorHandlers()
}

function snapOrbitTargetToPivot(controls) {
  if (!controls?.target || !orbitPivot) return
  controls.target.set(orbitPivot.x, orbitPivot.y, orbitPivot.z)
}

function rememberOrbitPivotFromTarget(controls) {
  if (!controls?.target) return
  orbitPivot = {
    x: controls.target.x,
    y: controls.target.y,
    z: controls.target.z
  }
}

function installOrbitDistanceAdapt(controls) {
  if (!controls) return
  if (!orbitBaseUpdate) {
    orbitBaseUpdate = controls.update.bind(controls)
  }
  const base = orbitBaseUpdate
  const adapted = function adaptedOrbitUpdate() {
    try {
      const dist = typeof controls.getDistance === 'function'
        ? controls.getDistance()
        : controls.object.position.distanceTo(controls.target)
      const safeDist = Math.max(dist, 0.02)
      const boost = clamp(orbitRefDistance / safeDist, 1, 6)
      controls.panSpeed = clamp(1.15 * boost, 1.15, 4.5)
      controls.zoomSpeed = clamp(1.35 * Math.sqrt(boost), 1.35, 4.0)
      controls.rotateSpeed = clamp(0.8 + boost * 0.03, 0.8, 1.2)
      controls.dampingFactor = safeDist < orbitRefDistance * 0.15 ? 0.16 : 0.1
    } catch (_) {
      /* ignore */
    }
    // 不再在 update 里改写 target，否则右键平移会被左键旋转“还原”
    return base.call(controls)
  }
  controls.update = adapted
  if (viewMode.value === 'orbit') {
    orbitUpdateOriginal = adapted
  }
}

/**
 * 用世界坐标包围盒求中心（对 scene 的 180°@X 等变换友好），避免轨道焦点漂到镜像点。
 */
function computeSceneCenter(v) {
  const mesh = v?.splatMesh || v?.getSplatMesh?.()
  if (!mesh) return null

  const worldBox = new THREE.Box3()
  const p = new THREE.Vector3()
  let filled = false

  try {
    const splatCount =
      (typeof mesh.getSplatCount === 'function' ? mesh.getSplatCount(true) : 0) ||
      (typeof mesh.getSplatCount === 'function' ? mesh.getSplatCount() : 0) ||
      0
    if (splatCount > 0 && typeof mesh.getSplatCenter === 'function') {
      const step = Math.max(1, Math.floor(splatCount / 200))
      for (let i = 0; i < splatCount; i += step) {
        mesh.getSplatCenter(i, p, true)
        if (Number.isFinite(p.x) && Number.isFinite(p.y) && Number.isFinite(p.z)) {
          worldBox.expandByPoint(p)
          filled = true
        }
      }
    }
  } catch (_) {
    /* ignore sample errors */
  }

  if (!filled) {
    const box = mesh.boundingBox
    if (!box || (typeof box.isEmpty === 'function' && box.isEmpty())) return null
    const scene = typeof v.getSplatScene === 'function' ? v.getSplatScene(0) : null
    const corners = [
      new THREE.Vector3(box.min.x, box.min.y, box.min.z),
      new THREE.Vector3(box.min.x, box.min.y, box.max.z),
      new THREE.Vector3(box.min.x, box.max.y, box.min.z),
      new THREE.Vector3(box.min.x, box.max.y, box.max.z),
      new THREE.Vector3(box.max.x, box.min.y, box.min.z),
      new THREE.Vector3(box.max.x, box.min.y, box.max.z),
      new THREE.Vector3(box.max.x, box.max.y, box.min.z),
      new THREE.Vector3(box.max.x, box.max.y, box.max.z)
    ]
    if (scene) {
      try {
        scene.updateMatrix?.()
        scene.updateMatrixWorld?.(true)
        const m = scene.matrixWorld || scene.matrix
        corners.forEach((c) => {
          c.applyMatrix4(m)
          worldBox.expandByPoint(c)
        })
        filled = true
      } catch (_) {
        /* fall through */
      }
    }
    if (!filled) {
      // 兼容旧逻辑：rotation [1,0,0,0] = 180°@X → (x,-y,-z)
      worldBox.set(
        new THREE.Vector3(box.min.x, -box.max.y, -box.max.z),
        new THREE.Vector3(box.max.x, -box.min.y, -box.min.z)
      )
      filled = true
    }
  }

  if (!filled || worldBox.isEmpty()) return null
  const center = worldBox.getCenter(new THREE.Vector3())
  const size = worldBox.getSize(new THREE.Vector3())
  const radius = Math.max(size.x, size.y, size.z, 0.2) * 0.85
  return { x: center.x, y: center.y, z: center.z, radius }
}

function applyHomePose(v, pose) {
  if (!v || !pose) return
  const cam = v.camera
  const controls = v.controls
  const prevDamping = controls ? controls.enableDamping : false

  if (controls) {
    controls.enableDamping = false
    clearOrbitInertia(controls)
  }

  if (cam) {
    cam.up.set(0, 1, 0)
    cam.position.set(pose.px, pose.py, pose.pz)
    cam.near = pose.near
    cam.far = pose.far
    cam.updateProjectionMatrix()
    cam.lookAt(pose.tx, pose.ty, pose.tz)
  }
  if (controls) {
    controls.target.set(pose.tx, pose.ty, pose.tz)
    if (controls.object?.position) {
      controls.object.position.set(pose.px, pose.py, pose.pz)
    }
    if (typeof controls.update === 'function') controls.update()
    clearOrbitInertia(controls)
    controls.saveState?.()
    controls.enableDamping = prevDamping
  }
  syncWalkAnglesFromCamera(v)
  v.forceRenderNextFrame?.()
}

function frameCameraToScene(v) {
  try {
    const center = computeSceneCenter(v)
    if (!center) return
    sceneRadius = center.radius
    orbitPivot = { x: center.x, y: center.y, z: center.z }
    walkBounds = {
      minX: center.x - center.radius * 2.5,
      maxX: center.x + center.radius * 2.5,
      minY: center.y - center.radius * 2.5,
      maxY: center.y + center.radius * 2.5,
      minZ: center.z - center.radius * 2.5,
      maxZ: center.z + center.radius * 2.5
    }
    const pose = {
      tx: center.x,
      ty: center.y,
      tz: center.z,
      px: center.x + center.radius * 0.35,
      py: center.y + center.radius * 0.45,
      pz: center.z + center.radius,
      // 漫游出生点：场景中心附近、略低一点的「站立」高度
      wx: center.x,
      wy: center.y,
      wz: center.z + center.radius * 0.15,
      near: Math.max(0.02, center.radius / 400),
      far: Math.max(5000, center.radius * 50)
    }
    homePose = pose
    setupStudioHelpers(v, center)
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
    if (v.camera?.isPerspectiveCamera) {
      v.camera.aspect = w / h
      v.camera.updateProjectionMatrix()
    }
    v.forceRenderNextFrame?.()
  } catch (_) {
    /* ignore */
  }
}

function clamp(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v))
}

/** 读取相机世界空间前方向（-Z） */
function getCameraForward(cam) {
  if (!cam) return { x: 0, y: 0, z: -1 }
  cam.updateMatrixWorld?.(true)
  const m = cam.matrixWorld?.elements
  if (m && m.length >= 11) {
    return { x: -m[8], y: -m[9], z: -m[10] }
  }
  return { x: 0, y: 0, z: -1 }
}

function syncWalkAnglesFromCamera(v) {
  const cam = v?.camera
  if (!cam) return
  const e = getCameraForward(cam)
  const len = Math.hypot(e.x, e.y, e.z) || 1
  const dx = e.x / len
  const dy = e.y / len
  const dz = e.z / len
  walkYaw = Math.atan2(-dx, -dz)
  walkPitch = Math.asin(clamp(dy, -0.99, 0.99))
}

function applyWalkOrientation(cam) {
  const cy = Math.cos(walkYaw)
  const sy = Math.sin(walkYaw)
  const cp = Math.cos(walkPitch)
  const sp = Math.sin(walkPitch)
  // 前方向（Three.js 相机默认看 -Z）
  const fx = -sy * cp
  const fy = sp
  const fz = -cy * cp
  cam.up.set(0, 1, 0)
  cam.lookAt(cam.position.x + fx, cam.position.y + fy, cam.position.z + fz)
  return { fx, fy, fz, rx: cy, rz: -sy }
}

function tickWalk() {
  if (!viewer?.camera || viewMode.value !== 'walk') return false
  const cam = viewer.camera
  const now = performance.now()
  const dt = walkLastTs ? Math.min(0.05, (now - walkLastTs) / 1000) : 0.016
  walkLastTs = now

  const dir = applyWalkOrientation(cam)
  const { fx, fy, fz, rx, rz } = dir

  let forward = 0
  let strafe = 0
  let vertical = 0
  if (pressedKeys.has('KeyW') || pressedKeys.has('ArrowUp')) forward += 1
  if (pressedKeys.has('KeyS') || pressedKeys.has('ArrowDown')) forward -= 1
  if (pressedKeys.has('KeyA') || pressedKeys.has('ArrowLeft')) strafe -= 1
  if (pressedKeys.has('KeyD') || pressedKeys.has('ArrowRight')) strafe += 1
  if (pressedKeys.has('Space')) vertical += 1
  if (pressedKeys.has('ControlLeft') || pressedKeys.has('ControlRight') || pressedKeys.has('KeyC')) vertical -= 1

  const sprint = pressedKeys.has('ShiftLeft') || pressedKeys.has('ShiftRight')
  const speed = MOVE_BASE * Math.max(0.4, sceneRadius * 0.35) * (sprint ? 2.4 : 1)

  if (forward || strafe || vertical) {
    const fl = Math.hypot(fx, fz) || 1
    const fxx = fx / fl
    const fzz = fz / fl
    cam.position.x += (fxx * forward + rx * strafe) * speed * dt
    cam.position.z += (fzz * forward + rz * strafe) * speed * dt
    cam.position.y += vertical * speed * dt
  }

  if (walkBounds) {
    cam.position.x = clamp(cam.position.x, walkBounds.minX, walkBounds.maxX)
    cam.position.y = clamp(cam.position.y, walkBounds.minY, walkBounds.maxY)
    cam.position.z = clamp(cam.position.z, walkBounds.minZ, walkBounds.maxZ)
  }

  // 让 orbit target 跟在正前方，切回轨道模式时不至于乱跳
  const lookDist = Math.max(0.8, sceneRadius * 0.25)
  if (viewer.controls?.target) {
    viewer.controls.target.set(
      cam.position.x + fx * lookDist,
      cam.position.y + fy * lookDist,
      cam.position.z + fz * lookDist
    )
  }

  viewer.forceRenderNextFrame?.()
  return false
}

function isTypingTarget(el) {
  if (!el) return false
  const tag = el.tagName
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable
}

function onWalkKeyDown(e) {
  if (viewMode.value !== 'walk') return
  if (isTypingTarget(e.target)) return
  const code = e.code
  if (
    code === 'KeyW' || code === 'KeyA' || code === 'KeyS' || code === 'KeyD' ||
    code === 'ArrowUp' || code === 'ArrowDown' || code === 'ArrowLeft' || code === 'ArrowRight' ||
    code === 'Space' || code === 'ShiftLeft' || code === 'ShiftRight' ||
    code === 'ControlLeft' || code === 'ControlRight' || code === 'KeyC'
  ) {
    e.preventDefault()
    pressedKeys.add(code)
  }
  if (code === 'Escape' && document.pointerLockElement) {
    document.exitPointerLock?.()
  }
}

function onWalkKeyUp(e) {
  pressedKeys.delete(e.code)
}

function onPointerLockChange() {
  const canvas = viewer?.renderer?.domElement
  pointerLocked.value = !!canvas && document.pointerLockElement === canvas
}

function onWalkCanvasClick() {
  if (viewMode.value !== 'walk') return
  const canvas = viewer?.renderer?.domElement
  if (!canvas || document.pointerLockElement === canvas) return
  canvas.requestPointerLock?.()
}

function onWalkPointerDown(e) {
  if (viewMode.value !== 'walk') return
  if (pointerLocked.value) return
  if (e.button !== 0) return
  lookDragging = true
  lookLastX = e.clientX
  lookLastY = e.clientY
  e.currentTarget?.setPointerCapture?.(e.pointerId)
}

function onWalkPointerMove(e) {
  if (viewMode.value !== 'walk') return
  let dx = 0
  let dy = 0
  if (pointerLocked.value) {
    dx = e.movementX || 0
    dy = e.movementY || 0
  } else if (lookDragging) {
    dx = e.clientX - lookLastX
    dy = e.clientY - lookLastY
    lookLastX = e.clientX
    lookLastY = e.clientY
  } else {
    return
  }
  if (!dx && !dy) return
  walkYaw -= dx * LOOK_SENS
  walkPitch -= dy * LOOK_SENS
  walkPitch = clamp(walkPitch, -1.2, 1.2)
  if (viewer?.camera) applyWalkOrientation(viewer.camera)
  viewer?.forceRenderNextFrame?.()
}

function onWalkPointerUp(e) {
  lookDragging = false
  try {
    e.currentTarget?.releasePointerCapture?.(e.pointerId)
  } catch (_) {
    /* ignore */
  }
}

function attachWalkListeners() {
  window.addEventListener('keydown', onWalkKeyDown)
  window.addEventListener('keyup', onWalkKeyUp)
  document.addEventListener('pointerlockchange', onPointerLockChange)
  const canvas = viewer?.renderer?.domElement
  if (!canvas) return
  canvas.addEventListener('click', onWalkCanvasClick)
  canvas.addEventListener('pointerdown', onWalkPointerDown)
  canvas.addEventListener('pointermove', onWalkPointerMove)
  canvas.addEventListener('pointerup', onWalkPointerUp)
  canvas.addEventListener('pointercancel', onWalkPointerUp)
  canvas.addEventListener('lostpointercapture', onWalkPointerUp)
}

function enterWalkMode() {
  if (!viewer?.controls || !viewer.camera) return
  const controls = viewer.controls
  controls.enabled = false
  clearOrbitInertia(controls)
  const canvas = viewer.renderer?.domElement
  if (canvas) canvas.style.cursor = 'crosshair'
  try {
    controls.stopListenToKeyEvents?.()
  } catch (_) {
    /* ignore */
  }

  if (!orbitUpdateOriginal) {
    orbitUpdateOriginal = controls.update.bind(controls)
  }
  walkLastTs = 0
  syncWalkAnglesFromCamera(viewer)
  controls.update = tickWalk
  attachWalkListeners()
  viewer.forceRenderNextFrame?.()
}

function enterOrbitMode() {
  cleanupWalkListeners()
  if (!viewer?.controls) return
  const controls = viewer.controls
  restoreOrbitUpdate()
  installOrbitDistanceAdapt(controls)
  controls.enabled = true
  clearOrbitInertia(controls)
  attachOrbitCursorHandlers()
  // 切回轨道：焦点回到物体中心，保证绕物体转
  if (orbitPivot) {
    snapOrbitTargetToPivot(controls)
  } else if (homePose) {
    controls.target.set(homePose.tx, homePose.ty, homePose.tz)
  }
  try {
    controls.listenToKeyEvents?.(window)
  } catch (_) {
    /* ignore */
  }
  controls.enableDamping = true
  controls.update?.()
  controls.saveState?.()
  viewer.forceRenderNextFrame?.()
}

function setViewMode(mode) {
  if (!viewer || (mode !== 'orbit' && mode !== 'walk')) return
  if (viewMode.value === mode) {
    if (mode === 'walk' && !pointerLocked.value) onWalkCanvasClick()
    return
  }
  viewMode.value = mode
  if (mode === 'walk') enterWalkMode()
  else enterOrbitMode()
}

function resetView() {
  if (!viewer) return
  if (!homePose) {
    frameCameraToScene(viewer)
    return
  }
  // 回正同时恢复绕物体旋转的焦点
  orbitPivot = { x: homePose.tx, y: homePose.ty, z: homePose.tz }
  if (viewMode.value === 'walk') {
    const cam = viewer.camera
    if (cam) {
      cam.position.set(
        homePose.wx ?? homePose.px,
        homePose.wy ?? homePose.py,
        homePose.wz ?? homePose.pz
      )
      walkYaw = 0
      walkPitch = 0
      applyWalkOrientation(cam)
      cam.near = homePose.near
      cam.far = homePose.far
      cam.updateProjectionMatrix()
    }
    viewer.forceRenderNextFrame?.()
    return
  }
  snapOrbitTargetToPivot(viewer.controls)
  applyHomePose(viewer, homePose)
}

async function toggleFullscreen() {
  const el = shellRef.value
  if (!el) return
  try {
    if (!document.fullscreenElement) await el.requestFullscreen()
    else await document.exitFullscreen()
  } catch (e) {
    console.warn('[SplatPlyViewer] fullscreen failed', e)
  }
}

function onFullscreenChange() {
  isFullscreen.value = document.fullscreenElement === shellRef.value
  nextTick(() => {
    if (viewer) forceViewerResize(viewer)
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
    if (!(blob instanceof Blob)) throw new Error('PLY 响应无效')
    const magic = await blob.slice(0, 4).text()
    if (!magic.startsWith('ply')) {
      throw new Error('未拿到有效 PLY（请重新登录后再开）')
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
    try {
      viewer.renderer?.setClearColor?.(STUDIO_BG, 1)
    } catch (_) {
      /* ignore */
    }

    await viewer.addSplatScene(objectUrl, {
      showLoadingUI: false,
      progressiveLoad: false,
      format: GaussianSplats3D.SceneFormat.Ply,
      splatAlphaRemovalThreshold: Math.max(1, Number(alphaCut.value) || 8),
      rotation: [1, 0, 0, 0]
    })
    if (token !== mountToken) return

    frameCameraToScene(viewer)
    forceViewerResize(viewer)
    applySplatScale()
    viewer.start()
    ready.value = true

    setTimeout(() => {
      if (token === mountToken && viewer) {
        forceViewerResize(viewer)
        frameCameraToScene(viewer)
        applySplatScale()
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
  if (document.fullscreenElement === shellRef.value) {
    document.exitFullscreen().catch(() => {})
  }
  mountToken += 1
  cleanup()
})
</script>

<style scoped>
.splat-ply-shell {
  position: relative;
  width: 100%;
  height: 100%;
  min-height: 420px;
  background: #0b0d12;
  overflow: hidden;
  border-radius: 8px;
}
.splat-ply-shell.is-fullscreen {
  border-radius: 0;
  background: #0b0d12;
}
.splat-ply-host {
  position: absolute;
  inset: 0;
  z-index: 1;
}
.splat-ply-host :deep(canvas) {
  display: block;
  width: 100% !important;
  height: 100% !important;
  touch-action: none;
  cursor: grab;
  background: #0b0d12;
}
.splat-ply-shell.is-walk .splat-ply-host :deep(canvas) {
  cursor: crosshair;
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
  z-index: 30;
  display: flex;
  flex-wrap: wrap;
  justify-content: flex-end;
  gap: 8px;
  max-width: calc(100% - 24px);
  pointer-events: auto;
}
.splat-ply-tune {
  position: absolute;
  left: 12px;
  top: 12px;
  z-index: 30;
  display: flex;
  flex-direction: column;
  gap: 8px;
  padding: 10px 12px;
  border-radius: 8px;
  background: rgba(20, 20, 20, 0.72);
  border: 1px solid rgba(255, 255, 255, 0.16);
  backdrop-filter: blur(8px);
  pointer-events: auto;
  min-width: 168px;
}
.splat-tune-row {
  display: flex;
  align-items: center;
  gap: 8px;
  color: rgba(255, 255, 255, 0.88);
  font-size: 12px;
}
.splat-tune-row span {
  width: 42px;
  flex-shrink: 0;
}
.splat-tune-row input[type='range'] {
  flex: 1;
  min-width: 90px;
}
.splat-tune-row select {
  flex: 1;
  height: 26px;
  border-radius: 6px;
  border: 1px solid rgba(255, 255, 255, 0.2);
  background: rgba(0, 0, 0, 0.35);
  color: #f5f5f5;
  font-size: 12px;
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
  pointer-events: auto;
  backdrop-filter: blur(8px);
  transition: background 0.15s ease, border-color 0.15s ease;
}
.splat-tool-btn:hover {
  background: rgba(40, 40, 40, 0.88);
  border-color: rgba(255, 255, 255, 0.32);
}
.splat-tool-btn.active {
  background: rgba(64, 128, 255, 0.35);
  border-color: rgba(120, 170, 255, 0.65);
}
.splat-ply-hint {
  position: absolute;
  left: 12px;
  bottom: 10px;
  z-index: 4;
  max-width: calc(100% - 24px);
  padding: 4px 10px;
  border-radius: 6px;
  background: rgba(0, 0, 0, 0.45);
  color: rgba(255, 255, 255, 0.72);
  font-size: 12px;
  pointer-events: none;
}
.splat-ply-crosshair {
  position: absolute;
  left: 50%;
  top: 50%;
  z-index: 3;
  width: 14px;
  height: 14px;
  margin: -7px 0 0 -7px;
  pointer-events: none;
  opacity: 0.55;
}
.splat-ply-crosshair::before,
.splat-ply-crosshair::after {
  content: '';
  position: absolute;
  background: #fff;
}
.splat-ply-crosshair::before {
  left: 6px;
  top: 0;
  width: 2px;
  height: 14px;
}
.splat-ply-crosshair::after {
  left: 0;
  top: 6px;
  width: 14px;
  height: 2px;
}
</style>

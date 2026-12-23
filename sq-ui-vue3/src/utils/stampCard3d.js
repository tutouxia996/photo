/**
 * 邮票 3D 卡片（交互对齐火车票查看：拖转 / 滚轮缩放）
 */
import * as THREE from 'three'

export function createStampState() {
  return {
    renderer: null,
    scene: null,
    camera: null,
    cardGroup: null,
    frontTexture: null,
    backTexture: null,
    animationFrameId: null,
    isDragging: false,
    previousMousePosition: { x: 0, y: 0 },
    targetRotation: { x: -0.22, y: 0.48 },
    initialized: false
  }
}

export const ZOOM_MIN = 0.55
export const ZOOM_MAX = 2.2
export const ZOOM_STEP = 0.09
export const CAMERA_BASE_Z = 5.6

export function initStampCard(container, frontCanvas, backCanvas, state, config) {
  if (state.initialized) return false
  const width = container.clientWidth
  const height = container.clientHeight
  if (width < 8 || height < 8) return false

  state.initialized = true
  state.scene = new THREE.Scene()
  state.camera = new THREE.PerspectiveCamera(42, width / height, 0.05, 1000)
  updateZoom(state, config.zoom)

  state.renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true })
  state.renderer.setSize(width, height)
  state.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2))
  state.renderer.setClearColor(0x000000, 0)
  container.appendChild(state.renderer.domElement)

  createMesh(state, frontCanvas, backCanvas)
  state.scene.add(new THREE.AmbientLight(0xffffff, 1.05))
  const key = new THREE.DirectionalLight(0xfff2e0, 0.35)
  key.position.set(2, 3, 4)
  state.scene.add(key)
  return true
}

export function updateZoom(state, zoom) {
  if (!state.camera) return
  state.camera.position.z = CAMERA_BASE_Z / Math.max(0.01, zoom)
  state.camera.updateProjectionMatrix()
}

function createMesh(state, frontCanvas, backCanvas) {
  const aspect = frontCanvas.width / Math.max(1, frontCanvas.height)
  const cardW = 3.2
  const cardH = cardW / aspect
  // 真实邮票纸很薄；过厚会像「厚卡片 + 侧面边框」
  const depth = 0.006

  state.frontTexture = new THREE.CanvasTexture(frontCanvas)
  state.backTexture = new THREE.CanvasTexture(backCanvas)
  state.frontTexture.colorSpace = THREE.SRGBColorSpace
  state.backTexture.colorSpace = THREE.SRGBColorSpace
  state.frontTexture.anisotropy = 8
  state.backTexture.anisotropy = 8
  state.frontTexture.premultiplyAlpha = true
  state.backTexture.premultiplyAlpha = true

  const geo = new THREE.BoxGeometry(cardW, cardH, depth)
  const edge = new THREE.MeshBasicMaterial({
    color: 0xc8bba8,
    transparent: true,
    opacity: 0.55,
    depthWrite: false
  })
  const frontMat = new THREE.MeshBasicMaterial({
    map: state.frontTexture,
    transparent: true,
    alphaTest: 0.08,
    side: THREE.FrontSide,
    depthWrite: true
  })
  const backMat = new THREE.MeshBasicMaterial({
    map: state.backTexture,
    transparent: true,
    alphaTest: 0.08,
    side: THREE.FrontSide,
    depthWrite: true
  })
  const mats = [edge, edge, edge, edge, frontMat, backMat]
  const mesh = new THREE.Mesh(geo, mats)
  state.cardGroup = new THREE.Group()
  state.cardGroup.add(mesh)
  state.scene.add(state.cardGroup)
}

export function bindEvents(container, state, config, onConfig) {
  const onPointerDown = (e) => {
    state.isDragging = true
    state.previousMousePosition = { x: e.clientX, y: e.clientY }
    container.setPointerCapture?.(e.pointerId)
  }
  const onPointerMove = (e) => {
    if (!state.isDragging) return
    const dx = e.clientX - state.previousMousePosition.x
    const dy = e.clientY - state.previousMousePosition.y
    state.targetRotation.y += dx * 0.008
    state.targetRotation.x += dy * 0.008
    state.targetRotation.x = Math.max(-1.1, Math.min(1.1, state.targetRotation.x))
    state.previousMousePosition = { x: e.clientX, y: e.clientY }
  }
  const onPointerUp = (e) => {
    state.isDragging = false
    try {
      container.releasePointerCapture?.(e.pointerId)
    } catch (_) {
      /* ignore */
    }
  }
  const onWheel = (e) => {
    e.preventDefault()
    const next = Math.min(
      ZOOM_MAX,
      Math.max(ZOOM_MIN, (config.zoom || 1) + (e.deltaY < 0 ? ZOOM_STEP : -ZOOM_STEP))
    )
    onConfig({ zoom: next })
    updateZoom(state, next)
  }
  const onResize = () => {
    if (!state.renderer || !state.camera) return
    const w = container.clientWidth
    const h = container.clientHeight
    if (w < 8 || h < 8) return
    state.camera.aspect = w / h
    state.camera.updateProjectionMatrix()
    state.renderer.setSize(w, h)
  }

  container.addEventListener('pointerdown', onPointerDown)
  window.addEventListener('pointermove', onPointerMove)
  window.addEventListener('pointerup', onPointerUp)
  container.addEventListener('wheel', onWheel, { passive: false })
  window.addEventListener('resize', onResize)

  return () => {
    container.removeEventListener('pointerdown', onPointerDown)
    window.removeEventListener('pointermove', onPointerMove)
    window.removeEventListener('pointerup', onPointerUp)
    container.removeEventListener('wheel', onWheel)
    window.removeEventListener('resize', onResize)
  }
}

export function animate(state, config) {
  const tick = () => {
    state.animationFrameId = requestAnimationFrame(tick)
    if (!state.renderer || !state.scene || !state.camera) return
    if (state.cardGroup) {
      state.cardGroup.rotation.x += (state.targetRotation.x - state.cardGroup.rotation.x) * 0.12
      state.cardGroup.rotation.y += (state.targetRotation.y - state.cardGroup.rotation.y) * 0.12
      if (config.autoRotate) {
        state.targetRotation.y += 0.004 * (config.rotationSpeed || 0.5)
      }
    }
    state.renderer.render(state.scene, state.camera)
  }
  tick()
}

export function disposeStampCard(container, state) {
  if (state.animationFrameId) {
    cancelAnimationFrame(state.animationFrameId)
    state.animationFrameId = null
  }
  if (state.frontTexture) state.frontTexture.dispose()
  if (state.backTexture) state.backTexture.dispose()
  if (state.cardGroup) {
    state.cardGroup.traverse((obj) => {
      if (obj.geometry) obj.geometry.dispose()
      if (obj.material) {
        if (Array.isArray(obj.material)) obj.material.forEach((m) => m.dispose())
        else obj.material.dispose()
      }
    })
  }
  if (state.renderer) {
    const el = state.renderer.domElement
    state.renderer.dispose()
    if (container && el?.parentNode === container) container.removeChild(el)
  }
  state.renderer = null
  state.scene = null
  state.camera = null
  state.cardGroup = null
  state.frontTexture = null
  state.backTexture = null
  state.initialized = false
}

/** 正面直接用抠好的票面（保留透明齿孔）；背面同轮廓浅色纸，无额外边框垫层 */
export async function paintStampFaces(imageUrl) {
  const img = await loadImage(imageUrl)
  const max = 1600
  const scale = Math.min(1, max / Math.max(img.width, img.height))
  const iw = Math.max(8, Math.round(img.width * scale))
  const ih = Math.max(8, Math.round(img.height * scale))

  const front = document.createElement('canvas')
  front.width = iw
  front.height = ih
  const fctx = front.getContext('2d')
  fctx.clearRect(0, 0, iw, ih)
  fctx.drawImage(img, 0, 0, iw, ih)

  const back = document.createElement('canvas')
  back.width = iw
  back.height = ih
  const bctx = back.getContext('2d')
  bctx.clearRect(0, 0, iw, ih)
  // 用正面 alpha 做背面纸纹遮罩，避免矩形底板露边
  bctx.drawImage(front, 0, 0)
  bctx.globalCompositeOperation = 'source-in'
  const g = bctx.createLinearGradient(0, 0, iw, ih)
  g.addColorStop(0, '#ebe4d8')
  g.addColorStop(1, '#d4c9b8')
  bctx.fillStyle = g
  bctx.fillRect(0, 0, iw, ih)
  bctx.globalCompositeOperation = 'source-atop'
  bctx.fillStyle = 'rgba(80,60,40,0.05)'
  for (let i = 0; i < 28; i++) {
    bctx.fillRect(Math.random() * iw, Math.random() * ih, 1.5, 14)
  }
  bctx.globalCompositeOperation = 'source-over'

  return { front, back }
}

function loadImage(url) {
  return new Promise((resolve, reject) => {
    const img = new Image()
    img.crossOrigin = 'anonymous'
    img.onload = () => resolve(img)
    img.onerror = () => reject(new Error('邮票图片加载失败'))
    img.src = url
  })
}

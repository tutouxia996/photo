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
  const depth = 0.028

  state.frontTexture = new THREE.CanvasTexture(frontCanvas)
  state.backTexture = new THREE.CanvasTexture(backCanvas)
  state.frontTexture.colorSpace = THREE.SRGBColorSpace
  state.backTexture.colorSpace = THREE.SRGBColorSpace
  state.frontTexture.anisotropy = 8
  state.backTexture.anisotropy = 8

  const geo = new THREE.BoxGeometry(cardW, cardH, depth)
  const edge = new THREE.MeshBasicMaterial({ color: 0xd9cfc0 })
  const mats = [
    edge,
    edge,
    edge,
    edge,
    new THREE.MeshBasicMaterial({ map: state.frontTexture }),
    new THREE.MeshBasicMaterial({ map: state.backTexture })
  ]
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

/** 把图片画到正面（含齿孔感边框），背面浅色纸纹 */
export async function paintStampFaces(imageUrl) {
  const img = await loadImage(imageUrl)
  const max = 1600
  const scale = Math.min(1, max / Math.max(img.width, img.height))
  const iw = Math.round(img.width * scale)
  const ih = Math.round(img.height * scale)
  const pad = Math.max(10, Math.round(Math.min(iw, ih) * 0.045))

  const front = document.createElement('canvas')
  front.width = iw + pad * 2
  front.height = ih + pad * 2
  const fctx = front.getContext('2d')
  fctx.fillStyle = '#f4efe6'
  fctx.fillRect(0, 0, front.width, front.height)
  // 齿孔虚线
  fctx.strokeStyle = 'rgba(90,70,50,0.35)'
  fctx.setLineDash([3, 4])
  fctx.lineWidth = 1
  fctx.strokeRect(pad * 0.45, pad * 0.45, front.width - pad * 0.9, front.height - pad * 0.9)
  fctx.setLineDash([])
  fctx.drawImage(img, pad, pad, iw, ih)

  const back = document.createElement('canvas')
  back.width = front.width
  back.height = front.height
  const bctx = back.getContext('2d')
  const g = bctx.createLinearGradient(0, 0, back.width, back.height)
  g.addColorStop(0, '#ebe4d8')
  g.addColorStop(1, '#d9d0c2')
  bctx.fillStyle = g
  bctx.fillRect(0, 0, back.width, back.height)
  bctx.fillStyle = 'rgba(80,60,40,0.06)'
  for (let i = 0; i < 40; i++) {
    bctx.fillRect(Math.random() * back.width, Math.random() * back.height, 2, 18)
  }
  bctx.strokeStyle = 'rgba(90,70,50,0.25)'
  bctx.setLineDash([3, 4])
  bctx.strokeRect(pad * 0.45, pad * 0.45, back.width - pad * 0.9, back.height - pad * 0.9)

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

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
  // 双面薄片，不要 Box 侧面米色边（会看成「竖边条」）
  const gap = 0.002

  state.frontTexture = new THREE.CanvasTexture(frontCanvas)
  state.backTexture = new THREE.CanvasTexture(backCanvas)
  state.frontTexture.colorSpace = THREE.SRGBColorSpace
  state.backTexture.colorSpace = THREE.SRGBColorSpace
  state.frontTexture.anisotropy = 8
  state.backTexture.anisotropy = 8
  state.frontTexture.premultiplyAlpha = true
  state.backTexture.premultiplyAlpha = true

  const geo = new THREE.PlaneGeometry(cardW, cardH)
  const frontMat = new THREE.MeshBasicMaterial({
    map: state.frontTexture,
    transparent: true,
    alphaTest: 0.12,
    side: THREE.FrontSide,
    depthWrite: true
  })
  const backMat = new THREE.MeshBasicMaterial({
    map: state.backTexture,
    transparent: true,
    alphaTest: 0.12,
    side: THREE.FrontSide,
    depthWrite: true
  })
  const front = new THREE.Mesh(geo, frontMat)
  front.position.z = gap
  const back = new THREE.Mesh(geo, backMat)
  back.rotation.y = Math.PI
  back.position.z = -gap

  state.cardGroup = new THREE.Group()
  state.cardGroup.add(front)
  state.cardGroup.add(back)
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

/**
 * 正面直接用抠好的票面（保留透明齿孔）；
 * 背面同轮廓浅色纸，居中写入标题/志号等详情。
 * @param {string} imageUrl
 * @param {{ title?: string, catalogNo?: string, issueYear?: number|string, setTitle?: string, sortInSet?: number, remark?: string }=} meta
 */
export async function paintStampFaces(imageUrl, meta = null) {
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
  // 详情文字同样裁在票面 alpha 内，避免溢出齿孔外
  paintBackMeta(bctx, iw, ih, meta)
  bctx.globalCompositeOperation = 'source-over'

  return { front, back }
}

function paintBackMeta(ctx, iw, ih, meta) {
  if (!meta) return
  const title = String(meta.title || '').trim() || '未命名邮票'
  const catalog = String(meta.catalogNo || '').trim()
  const year = meta.issueYear != null && meta.issueYear !== '' ? String(meta.issueYear) : ''
  const setTitle = String(meta.setTitle || '').trim()
  const sortInSet = meta.sortInSet != null ? String(meta.sortInSet) : ''
  const remark = String(meta.remark || '').trim()

  const padX = Math.max(18, Math.round(iw * 0.12))
  const padY = Math.max(20, Math.round(ih * 0.1))
  const maxW = Math.max(40, iw - padX * 2)
  const titleSize = Math.max(18, Math.min(42, Math.round(Math.min(iw, ih) * 0.085)))
  const bodySize = Math.max(13, Math.min(24, Math.round(titleSize * 0.58)))
  const titleLineH = Math.round(titleSize * 1.25)
  const bodyLineH = Math.round(bodySize * 1.4)
  const gapAfterTitle = Math.round(titleSize * 0.28)
  const gapBeforeRemark = Math.round(bodySize * 0.2)
  const fontFamily = '"Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
  const cx = iw / 2

  // 先量排版，再整块水平/垂直居中绘制（不再做镜像）
  ctx.save()
  ctx.textAlign = 'center'
  ctx.textBaseline = 'top'

  ctx.font = `600 ${titleSize}px ${fontFamily}`
  const titleLines = wrapLines(ctx, title, maxW, 3)
  const bodyLines = []
  ctx.font = `400 ${bodySize}px ${fontFamily}`
  if (catalog) bodyLines.push(truncateToWidth(ctx, `志号  ${catalog}`, maxW))
  if (year) bodyLines.push(truncateToWidth(ctx, `年份  ${year}`, maxW))
  if (setTitle) {
    const setLine = sortInSet ? `套票  ${setTitle} · ${sortInSet}` : `套票  ${setTitle}`
    bodyLines.push(truncateToWidth(ctx, setLine, maxW))
  }
  const remarkLines = remark ? wrapLines(ctx, remark, maxW, 4) : []

  let blockH = titleLines.length * titleLineH
  if (bodyLines.length || remarkLines.length) blockH += gapAfterTitle
  blockH += bodyLines.length * bodyLineH
  if (remarkLines.length) {
    blockH += gapBeforeRemark
    blockH += remarkLines.length * bodyLineH
  }

  const usableH = Math.max(0, ih - padY * 2)
  let y = padY + Math.max(0, (usableH - blockH) / 2)

  ctx.font = `600 ${titleSize}px ${fontFamily}`
  ctx.fillStyle = 'rgba(52, 40, 28, 0.88)'
  for (const line of titleLines) {
    ctx.fillText(line, cx, y)
    y += titleLineH
  }

  if (bodyLines.length || remarkLines.length) y += gapAfterTitle

  ctx.font = `400 ${bodySize}px ${fontFamily}`
  ctx.fillStyle = 'rgba(70, 55, 40, 0.78)'
  for (const line of bodyLines) {
    ctx.fillText(line, cx, y)
    y += bodyLineH
  }

  if (remarkLines.length) {
    y += gapBeforeRemark
    ctx.fillStyle = 'rgba(70, 55, 40, 0.62)'
    for (const line of remarkLines) {
      ctx.fillText(line, cx, y)
      y += bodyLineH
    }
  }
  ctx.restore()
}

function wrapLines(ctx, text, maxW, maxLines) {
  const chars = Array.from(String(text || ''))
  if (!chars.length) return []
  const out = []
  let line = ''
  for (let i = 0; i < chars.length; i++) {
    const next = line + chars[i]
    if (ctx.measureText(next).width > maxW && line) {
      out.push(line)
      line = chars[i]
      if (out.length >= maxLines) {
        out[out.length - 1] = truncateToWidth(ctx, out[out.length - 1], maxW)
        return out
      }
    } else {
      line = next
    }
  }
  if (line) {
    if (out.length >= maxLines) {
      out[out.length - 1] = truncateToWidth(ctx, out[out.length - 1] + line, maxW)
    } else {
      out.push(truncateToWidth(ctx, line, maxW))
    }
  }
  return out
}

function truncateToWidth(ctx, text, maxW) {
  if (ctx.measureText(text).width <= maxW) return text
  const ell = '…'
  let s = text
  while (s.length > 1 && ctx.measureText(s + ell).width > maxW) {
    s = s.slice(0, -1)
  }
  return s + ell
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

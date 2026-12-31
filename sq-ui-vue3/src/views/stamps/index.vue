<template>
  <div class="stamps-page">
    <header class="stamps-header">
      <div>
        <h1 class="stamps-title">我的邮票</h1>
        <p class="stamps-lead">黑底拍摄可一图多票；自动识别后逐枚核对，不准时可拖四角或新增框选</p>
      </div>
      <div class="header-actions">
        <el-input
          v-model="keyword"
          clearable
          class="search-input"
          placeholder="搜索标题 / 志号"
          @clear="loadList"
          @keyup.enter="loadList"
        />
        <el-button :type="selectMode ? 'warning' : 'default'" @click="toggleSelectMode">
          {{ selectMode ? '取消选择' : '批量选择' }}
        </el-button>
        <el-button type="primary" @click="triggerPick">上传邮票</el-button>
        <input
          ref="fileInputRef"
          type="file"
          accept="image/*"
          multiple
          hidden
          @change="onFilesPicked"
        />
      </div>
    </header>

    <div v-if="selectMode && list.length" class="batch-bar">
      <el-checkbox
        :model-value="isAllSelected"
        :indeterminate="isIndeterminate"
        @change="toggleSelectAll"
      >
        全选（已选 {{ selectedIds.length }}）
      </el-checkbox>
      <el-button type="danger" :disabled="!selectedIds.length" :loading="batchRemoving" @click="onBatchRemove">
        删除所选
      </el-button>
    </div>

    <div v-loading="loading" class="stamps-body">
      <div v-if="!loading && !list.length" class="stamps-empty">
        <p>还没有私有邮票</p>
        <p class="hint">黑底拍摄后上传，系统会自动分枚抠图；识别不准时可手动框选</p>
      </div>

      <div v-else class="stamp-grid">
        <button
          v-for="item in list"
          :key="item.stampId"
          type="button"
          class="stamp-tile"
          :class="{ 'is-selected': selectedIds.includes(item.stampId), 'is-select-mode': selectMode }"
          @click="onTileClick(item)"
        >
          <span v-if="selectMode" class="tile-check" @click.stop>
            <el-checkbox
              :model-value="selectedIds.includes(item.stampId)"
              @change="(v) => toggleSelect(item.stampId, v)"
            />
          </span>
          <span class="stamp-frame">
            <img :src="mediaUrl(item.thumbUrl || item.imageUrl)" :alt="item.title" loading="lazy" />
          </span>
          <span class="stamp-caption">
            <span class="name">{{ item.title || '未命名' }}</span>
            <span v-if="item.catalogNo" class="meta">{{ item.catalogNo }}</span>
          </span>
          <span v-if="!selectMode" class="tile-ops" @click.stop>
            <el-button link type="primary" @click="editMeta(item)">编辑</el-button>
            <el-button link type="danger" @click="onRemove(item)">删除</el-button>
          </span>
        </button>
      </div>
    </div>

    <!-- 自动识别 + 四角手动框选矫正 -->
    <el-dialog
      v-model="cropVisible"
      title="识别并矫正邮票"
      width="960px"
      destroy-on-close
      append-to-body
      class="stamp-crop-dialog"
      @closed="resetCropQueue"
    >
      <div class="crop-dialog" v-loading="detecting || warping">
        <StampQuadEditor
          v-if="sourcePreviewUrl && currentCrop?.editQuad?.length === 4"
          :image-src="sourcePreviewUrl"
          v-model="currentCrop.editQuad"
          :quads="sameFileQuads"
          :active-index="sameFileActiveIndex"
          @change="onQuadChanged"
          @select="onSelectSiblingQuad"
        />
        <div class="crop-side">
          <div class="preview-wrap">
            <img
              v-if="currentCrop?.previewUrl"
              :src="currentCrop.previewUrl"
              class="preview-img"
              alt="矫正预览"
            />
            <p v-else class="preview-empty">{{ detecting ? '正在识别票面…' : '拖动四角后生成预览' }}</p>
          </div>
          <el-form label-width="72px" class="crop-form">
            <el-form-item label="标题">
              <el-input v-model="draftTitle" placeholder="可填套票名 / 自定义名" />
            </el-form-item>
            <el-form-item label="志号">
              <el-input v-model="draftCatalog" placeholder="可选，如 J1、T46" />
            </el-form-item>
            <el-form-item label="年份">
              <el-input-number v-model="draftYear" :min="1840" :max="2100" controls-position="right" />
            </el-form-item>
            <el-form-item>
              <el-button :loading="detecting" @click="reAutoDetect">重新识别</el-button>
              <el-button :disabled="!currentCrop?.initialQuad" @click="resetQuad">重置框选</el-button>
              <el-button :disabled="!currentFile" @click="addManualStamp">新增框选</el-button>
            </el-form-item>
            <p class="crop-hint">
              多枚时左侧一次框出全部，点选可微调；核对无误后点「全部入库」一次写入。
              <template v-if="currentCrop?.detectEngine">
                （{{ currentCrop.detectEngine.startsWith('local') ? '本地识别' : '模型检测' }}）
              </template>
              <template v-if="sameFileQuads.length > 1">
                （本图共 {{ sameFileQuads.length }} 枚）
              </template>
              原图会单独保留。
            </p>
          </el-form>
        </div>
      </div>
      <template #footer>
        <span class="dialog-foot">
          <span v-if="readyCropCount > 1" class="queue-tip">
            将入库 {{ readyCropCount }} 枚
          </span>
          <el-button @click="cropVisible = false">取消</el-button>
          <el-button
            type="primary"
            :loading="saving || warping"
            :disabled="!readyCropCount"
            @click="confirmAll"
          >
            {{ readyCropCount > 1 ? `全部入库（${readyCropCount}）` : '确认入库' }}
          </el-button>
        </span>
      </template>
    </el-dialog>

    <el-dialog v-model="editVisible" title="编辑邮票" width="480px" destroy-on-close>
      <el-form label-width="72px">
        <el-form-item label="标题">
          <el-input v-model="editForm.title" />
        </el-form-item>
        <el-form-item label="志号">
          <el-input v-model="editForm.catalogNo" />
        </el-form-item>
        <el-form-item label="年份">
          <el-input-number v-model="editForm.issueYear" :min="1840" :max="2100" controls-position="right" />
        </el-form-item>
        <el-form-item label="备注">
          <el-input v-model="editForm.remark" type="textarea" :rows="2" />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="editVisible = false">取消</el-button>
        <el-button type="primary" :loading="saving" @click="saveEdit">保存</el-button>
      </template>
    </el-dialog>

    <StampInspect :stamp="inspectStamp" @close="inspectStamp = null" />
  </div>
</template>

<script setup>
import { computed, defineAsyncComponent, onMounted, onUnmounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import { getToken } from '@/utils/auth'
import { isExternal } from '@/utils/validate'
import { addMyStamp, listMyStamps, removeMyStamp, updateMyStamp } from '@/api/stamps/mine'
import { applyManualQuadCrop, autoCropStamps, revokeCropPreview } from '@/utils/stampAutoCrop'
import StampQuadEditor from '@/components/StampQuadEditor/index.vue'

// 3D 查看依赖 three；勿同步引入，否则 Vite deps 缓存异常时整页路由加载失败
const StampInspect = defineAsyncComponent(() => import('@/components/StampInspect/index.vue'))

const list = ref([])
const loading = ref(false)
const keyword = ref('')
const fileInputRef = ref(null)
const selectMode = ref(false)
const selectedIds = ref([])
const batchRemoving = ref(false)

const isAllSelected = computed(
  () => list.value.length > 0 && selectedIds.value.length === list.value.length
)
const isIndeterminate = computed(
  () => selectedIds.value.length > 0 && selectedIds.value.length < list.value.length
)

/** 当前原图上全部识别框（一次画出） */
const sameFileEntries = computed(() => {
  const file = currentFile.value
  if (!file) return []
  return cropQueue.value
    .map((item, queueIndex) => ({ item, queueIndex }))
    .filter(({ item }) => item.file === file && item.crop?.editQuad?.length === 4)
})
const sameFileQuads = computed(() =>
  sameFileEntries.value.map(({ item }, i) => ({
    quad: item.crop.editQuad,
    label: String(i + 1)
  }))
)
const sameFileActiveIndex = computed(() => {
  const idx = sameFileEntries.value.findIndex((x) => x.queueIndex === cropIndex.value)
  return idx >= 0 ? idx : 0
})
const readyCropCount = computed(
  () => cropQueue.value.filter((x) => x?.crop?.blob || x?.crop?.editQuad?.length === 4).length
)

const cropVisible = ref(false)
const detecting = ref(false)
const warping = ref(false)
const cropQueue = ref([])
const cropIndex = ref(0)
const currentCrop = ref(null)
const currentFile = ref(null)
const sourcePreviewUrl = ref('')
const draftTitle = ref('')
const draftCatalog = ref('')
const draftYear = ref(undefined)
const saving = ref(false)

let quadWarpTimer = 0
let sourceUrlOwner = null

const editVisible = ref(false)
const editForm = reactive({
  stampId: null,
  title: '',
  catalogNo: '',
  issueYear: undefined,
  remark: ''
})

const inspectStamp = ref(null)

onMounted(() => {
  loadList()
})

onUnmounted(() => {
  resetCropQueue()
})

function mediaUrl(path) {
  if (!path) return ''
  if (isExternal(path) || path.startsWith('blob:') || path.startsWith('data:')) return path
  return import.meta.env.VITE_APP_BASE_API + path
}

async function loadList() {
  loading.value = true
  try {
    const res = await listMyStamps({ q: keyword.value || undefined })
    list.value = res.data || []
    // 列表刷新后去掉已不存在的选中项
    const alive = new Set(list.value.map((x) => x.stampId))
    selectedIds.value = selectedIds.value.filter((id) => alive.has(id))
  } catch (e) {
    list.value = []
    selectedIds.value = []
  } finally {
    loading.value = false
  }
}

function toggleSelectMode() {
  selectMode.value = !selectMode.value
  if (!selectMode.value) selectedIds.value = []
}

function toggleSelect(stampId, checked) {
  const id = Number(stampId)
  if (checked) {
    if (!selectedIds.value.includes(id)) selectedIds.value = [...selectedIds.value, id]
  } else {
    selectedIds.value = selectedIds.value.filter((x) => x !== id)
  }
}

function toggleSelectAll(checked) {
  selectedIds.value = checked ? list.value.map((x) => x.stampId) : []
}

function onTileClick(item) {
  if (selectMode.value) {
    const on = selectedIds.value.includes(item.stampId)
    toggleSelect(item.stampId, !on)
    return
  }
  openInspect(item)
}

function triggerPick() {
  fileInputRef.value?.click()
}

async function onFilesPicked(e) {
  const files = Array.from(e.target.files || [])
  e.target.value = ''
  if (!files.length) return
  // 队列项：{ file, crop? }；多枚时会拆成多条已识别结果
  cropQueue.value = files.map((file) => ({ file, crop: null }))
  cropIndex.value = 0
  await openCropAt(0)
}

function queueItemTitle(item) {
  const base = (item?.file?.name || item?.crop?.sourceName || 'stamp').replace(/\.[^.]+$/, '')
  if (item?.crop?.partTotal > 1) {
    return `${base} (${item.crop.partIndex + 1}/${item.crop.partTotal})`
  }
  return base
}

function ensureSourcePreview(file) {
  if (!file) return
  if (sourceUrlOwner === file && sourcePreviewUrl.value) return
  if (sourcePreviewUrl.value) URL.revokeObjectURL(sourcePreviewUrl.value)
  sourcePreviewUrl.value = URL.createObjectURL(file)
  sourceUrlOwner = file
}

async function openCropAt(index) {
  if (index < 0 || index >= cropQueue.value.length) {
    cropVisible.value = false
    resetCropQueue()
    await loadList()
    return
  }
  cropIndex.value = index
  const item = cropQueue.value[index]
  currentFile.value = item.file
  ensureSourcePreview(item.file)
  draftTitle.value = queueItemTitle(item)
  draftCatalog.value = ''
  draftYear.value = undefined
  cropVisible.value = true
  if (item.crop) {
    if (currentCrop.value && currentCrop.value !== item.crop) revokeCropPreview(currentCrop.value)
    currentCrop.value = item.crop
    detecting.value = false
    return
  }
  await runAutoDetect()
}

async function runAutoDetect() {
  const qIndex = cropIndex.value
  const item = cropQueue.value[qIndex]
  if (!item?.file) return
  if (currentCrop.value) revokeCropPreview(currentCrop.value)
  currentCrop.value = null
  ensureSourcePreview(item.file)
  detecting.value = true
  try {
    const { items } = await autoCropStamps(item.file)
    if (!items?.length) throw new Error('未识别到票面')
    if (items.length === 1) {
      item.crop = items[0]
      currentCrop.value = items[0]
      draftTitle.value = queueItemTitle(item)
      return
    }
    // 一图多枚：拆入队列，按阅读顺序逐枚确认
    const expanded = items.map((crop) => ({ file: item.file, crop }))
    cropQueue.value.splice(qIndex, 1, ...expanded)
    currentCrop.value = expanded[0].crop
    draftTitle.value = queueItemTitle(expanded[0])
    ElMessage.success(`识别到 ${items.length} 枚，请拖四角核对后逐枚入库`)
  } catch (err) {
    ElMessage.error(err?.message || '自动识别失败，请换一张更清晰的票面图')
    currentCrop.value = null
  } finally {
    detecting.value = false
  }
}

function resetQuad() {
  const crop = currentCrop.value
  if (!crop?.initialQuad?.length) return
  crop.editQuad = crop.initialQuad.map((p) => ({ x: p.x, y: p.y }))
  onQuadChanged(crop.editQuad)
}

function onQuadChanged(quad) {
  if (quadWarpTimer) clearTimeout(quadWarpTimer)
  quadWarpTimer = window.setTimeout(() => {
    applyQuadPreview(quad)
  }, 180)
}

function stashCurrentDraft() {
  const item = cropQueue.value[cropIndex.value]
  if (!item) return
  item.draftTitle = draftTitle.value
  item.draftCatalog = draftCatalog.value
  item.draftYear = draftYear.value
}

function loadItemDraft(item) {
  draftTitle.value = item?.draftTitle || queueItemTitle(item)
  draftCatalog.value = item?.draftCatalog || ''
  draftYear.value = item?.draftYear ?? undefined
}

/** 点选左侧某一框 → 切换到该枚编辑/预览（不重跑识别） */
function onSelectSiblingQuad(siblingIdx) {
  const entry = sameFileEntries.value[siblingIdx]
  if (!entry) return
  const { item, queueIndex } = entry
  if (queueIndex === cropIndex.value) return
  stashCurrentDraft()
  cropIndex.value = queueIndex
  currentFile.value = item.file
  ensureSourcePreview(item.file)
  currentCrop.value = item.crop
  loadItemDraft(item)
  // 若该枚尚无预览（例如刚新增框），补一次
  if (item.crop?.editQuad?.length === 4 && !item.crop.previewUrl) {
    applyQuadPreview(item.crop.editQuad)
  }
}

async function applyQuadPreview(quad) {
  const file = currentFile.value
  const crop = currentCrop.value
  if (!file || !crop || !quad?.length) return
  warping.value = true
  try {
    const result = await applyManualQuadCrop(file, quad, { maxEdge: 1600 })
    if (crop.previewUrl) URL.revokeObjectURL(crop.previewUrl)
    crop.blob = result.blob
    crop.previewUrl = result.previewUrl
    crop.width = result.width
    crop.height = result.height
    crop.angle = result.angle
    crop.hasTransparent = !!result.hasTransparent
    crop.manualCorrected = true
    if (result.hasTransparent && crop.sourceName && !/\.png$/i.test(crop.sourceName)) {
      crop.sourceName = crop.sourceName.replace(/\.[^.]+$/, '') + '.png'
    }
    // 入库用更高分辨率再算一次，预览用较快尺寸
    crop.pendingQuad = quad.map((p) => ({ x: p.x, y: p.y }))
  } catch (e) {
    ElMessage.warning(e?.message || '矫正预览失败')
  } finally {
    warping.value = false
  }
}

async function reAutoDetect() {
  const item = cropQueue.value[cropIndex.value]
  if (!item?.file) return
  const file = item.file
  // 同一原图拆出的多枚先合并回一条，再重新识别
  const start = cropQueue.value.findIndex((x) => x.file === file)
  if (start < 0) return
  let end = start
  while (end + 1 < cropQueue.value.length && cropQueue.value[end + 1].file === file) end++
  for (let i = start; i <= end; i++) {
    if (cropQueue.value[i]?.crop) revokeCropPreview(cropQueue.value[i].crop)
  }
  cropQueue.value.splice(start, end - start + 1, { file, crop: null })
  cropIndex.value = start
  currentCrop.value = null
  await runAutoDetect()
}

/** 识别漏票时：在当前原图上新增一枚居中框，可拖四角后入库 */
async function addManualStamp() {
  const file = currentFile.value
  if (!file) return
  const nat = currentCrop.value?.naturalSize
  let nw = nat?.w
  let nh = nat?.h
  if (!nw || !nh) {
    const url = sourcePreviewUrl.value || URL.createObjectURL(file)
    try {
      const img = await new Promise((resolve, reject) => {
        const el = new Image()
        el.onload = () => resolve(el)
        el.onerror = () => reject(new Error('原图加载失败'))
        el.src = url
      })
      nw = img.naturalWidth
      nh = img.naturalHeight
    } finally {
      if (!sourcePreviewUrl.value) URL.revokeObjectURL(url)
    }
  }
  const m = Math.min(nw, nh) * 0.18
  const editQuad = [
    { x: m, y: m },
    { x: nw - m, y: m },
    { x: nw - m, y: nh - m },
    { x: m, y: nh - m }
  ]
  const baseName = (file.name || 'stamp').replace(/\.[^.]+$/, '')
  const crop = {
    blob: null,
    previewUrl: null,
    width: 0,
    height: 0,
    angle: 0,
    hasTransparent: false,
    detectEngine: 'manual',
    editQuad,
    initialQuad: editQuad.map((p) => ({ x: p.x, y: p.y })),
    naturalSize: { w: nw, h: nh },
    analysisSize: { w: nw, h: nh },
    sourceName: `${baseName}-manual.png`,
    manualCorrected: true
  }
  const insertAt = cropIndex.value + 1
  cropQueue.value.splice(insertAt, 0, { file, crop })
  // 刷新同文件 part 序号
  const siblings = cropQueue.value.filter((x) => x.file === file)
  siblings.forEach((x, i) => {
    if (!x.crop) return
    x.crop.partIndex = i
    x.crop.partTotal = siblings.length
  })
  cropIndex.value = insertAt
  currentCrop.value = crop
  draftTitle.value = queueItemTitle(cropQueue.value[insertAt])
  draftCatalog.value = ''
  draftYear.value = undefined
  await applyQuadPreview(editQuad)
  ElMessage.success('已新增一枚，请拖四角对齐票面')
}

function resetCropQueue() {
  if (quadWarpTimer) {
    clearTimeout(quadWarpTimer)
    quadWarpTimer = 0
  }
  const seen = new Set()
  for (const item of cropQueue.value) {
    if (item?.crop?.previewUrl && !seen.has(item.crop.previewUrl)) {
      seen.add(item.crop.previewUrl)
      revokeCropPreview(item.crop)
    }
  }
  if (currentCrop.value?.previewUrl && !seen.has(currentCrop.value.previewUrl)) {
    revokeCropPreview(currentCrop.value)
  }
  if (sourcePreviewUrl.value) {
    URL.revokeObjectURL(sourcePreviewUrl.value)
    sourcePreviewUrl.value = ''
  }
  sourceUrlOwner = null
  currentCrop.value = null
  currentFile.value = null
  cropQueue.value = []
  cropIndex.value = 0
  detecting.value = false
  warping.value = false
}

async function skipCurrent() {
  const item = cropQueue.value[cropIndex.value]
  if (item?.crop) {
    revokeCropPreview(item.crop)
    item.crop = null
  }
  currentCrop.value = null
  await openCropAt(cropIndex.value + 1)
}

/** 同一原图多枚入库时复用已上传的 originalUrl，避免重复覆盖语义 */
const originalUploadCache = new WeakMap()

async function prepareCropBlob(file, done) {
  if (file && done.manualCorrected && done.editQuad?.length === 4) {
    const hi = await applyManualQuadCrop(file, done.editQuad, { maxEdge: 3200 })
    if (done.previewUrl) URL.revokeObjectURL(done.previewUrl)
    done.blob = hi.blob
    done.previewUrl = hi.previewUrl
    done.width = hi.width
    done.height = hi.height
    done.angle = hi.angle
    done.hasTransparent = !!hi.hasTransparent
    if (hi.hasTransparent) {
      done.sourceName = (done.sourceName || 'stamp').replace(/\.[^.]+$/, '') + '.png'
    }
  }
  if (!done.blob && done.editQuad?.length === 4 && file) {
    const hi = await applyManualQuadCrop(file, done.editQuad, { maxEdge: 3200 })
    done.blob = hi.blob
    done.previewUrl = hi.previewUrl
    done.width = hi.width
    done.height = hi.height
    done.angle = hi.angle
    done.hasTransparent = !!hi.hasTransparent
    if (hi.hasTransparent) {
      done.sourceName = (done.sourceName || 'stamp').replace(/\.[^.]+$/, '') + '.png'
    }
  }
  if (!done.blob) throw new Error('票面尚未生成，请稍候或拖动四角')
}

async function saveQueueItem(item) {
  const done = item.crop
  const origFile = item.file
  if (!done) throw new Error('缺少裁切结果')
  await prepareCropBlob(origFile, done)

  let originalUrl = null
  if (origFile) {
    if (originalUploadCache.has(origFile)) {
      originalUrl = originalUploadCache.get(origFile)
    } else {
      const origUp = await uploadOriginalFile(origFile)
      originalUrl = origUp.fileName || origUp.url
      originalUploadCache.set(origFile, originalUrl)
    }
  }
  const uploaded = await uploadBlob(done.blob, done.sourceName || origFile?.name || 'stamp.jpg')
  const title = item.draftTitle || queueItemTitle(item) || '未命名邮票'
  await addMyStamp({
    title,
    catalogNo: item.draftCatalog || '',
    issueYear: item.draftYear || null,
    imageUrl: uploaded.fileName || uploaded.url,
    thumbUrl: uploaded.fileName || uploaded.url,
    originalUrl,
    width: done.width,
    height: done.height
  })
  revokeCropPreview(done)
  item.crop = null
}

/** 一次入库队列中全部已识别票面 */
async function confirmAll() {
  stashCurrentDraft()
  const pending = cropQueue.value.filter((x) => x?.crop?.blob || x?.crop?.editQuad?.length === 4)
  if (!pending.length) {
    ElMessage.warning('请等待自动识别完成')
    return
  }
  saving.value = true
  warping.value = true
  let ok = 0
  try {
    for (const item of pending) {
      await saveQueueItem(item)
      ok++
    }
    ElMessage.success(ok > 1 ? `已全部入库 ${ok} 枚` : '已入库（原图已保留）')
    cropVisible.value = false
    resetCropQueue()
    await loadList()
  } catch (e) {
    if (e?.message) ElMessage.error(ok ? `已入库 ${ok} 枚后失败：${e.message}` : e.message)
    // 失败时刷新列表，保留未入库项继续改
    await loadList()
  } finally {
    warping.value = false
    saving.value = false
  }
}

async function uploadOriginalFile(file) {
  const fd = new FormData()
  const raw = file.name || 'stamp.jpg'
  const base = raw.replace(/\.[^.]+$/, '')
  const ext = (raw.match(/\.[^.]+$/) || ['.jpg'])[0]
  fd.append('file', file, `${base}-original${ext}`)
  const res = await fetch(import.meta.env.VITE_APP_BASE_API + '/common/upload', {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + getToken() },
    body: fd
  })
  const json = await res.json()
  if (json.code !== 200) {
    throw new Error(json.msg || '原图上传失败')
  }
  return json
}

async function uploadBlob(blob, name) {
  const fd = new FormData()
  const isPng = (blob.type || '').includes('png') || /\.png$/i.test(name || '')
  const fileName = (name || 'stamp.jpg').replace(/\.[^.]+$/, '') + (isPng ? '-crop.png' : '-crop.jpg')
  fd.append('file', blob, fileName)
  const res = await fetch(import.meta.env.VITE_APP_BASE_API + '/common/upload', {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + getToken() },
    body: fd
  })
  const json = await res.json()
  if (json.code !== 200) {
    throw new Error(json.msg || '上传失败')
  }
  return json
}

function openInspect(item) {
  inspectStamp.value = item
}

function editMeta(item) {
  editForm.stampId = item.stampId
  editForm.title = item.title || ''
  editForm.catalogNo = item.catalogNo || ''
  editForm.issueYear = item.issueYear || undefined
  editForm.remark = item.remark || ''
  editVisible.value = true
}

async function saveEdit() {
  saving.value = true
  try {
    await updateMyStamp({ ...editForm })
    ElMessage.success('已保存')
    editVisible.value = false
    await loadList()
  } finally {
    saving.value = false
  }
}

async function onRemove(item) {
  try {
    await ElMessageBox.confirm(`删除「${item.title || '未命名'}」？`, '提示', { type: 'warning' })
    await removeMyStamp(item.stampId)
    ElMessage.success('已删除')
    await loadList()
  } catch (e) {
    /* cancel */
  }
}

async function onBatchRemove() {
  const ids = [...selectedIds.value]
  if (!ids.length) return
  try {
    await ElMessageBox.confirm(`确定删除选中的 ${ids.length} 枚邮票？`, '批量删除', {
      type: 'warning',
      confirmButtonText: '删除',
      cancelButtonText: '取消'
    })
  } catch {
    return
  }
  batchRemoving.value = true
  let ok = 0
  let fail = 0
  try {
    for (const id of ids) {
      try {
        await removeMyStamp(id)
        ok++
      } catch {
        fail++
      }
    }
    if (fail) ElMessage.warning(`已删除 ${ok} 枚，失败 ${fail} 枚`)
    else ElMessage.success(`已删除 ${ok} 枚`)
    selectedIds.value = []
    if (!list.value.length || ok === list.value.length) selectMode.value = false
    await loadList()
  } finally {
    batchRemoving.value = false
  }
}
</script>

<style scoped lang="scss">
.stamps-page {
  min-height: calc(100vh - 84px);
  padding: 20px 22px 40px;
  background:
    radial-gradient(1100px 420px at 10% -8%, rgba(176, 120, 72, 0.12), transparent 58%),
    linear-gradient(180deg, #f3eee6 0%, #ebe4d8 100%);
  color: #2c241c;
}
.stamps-header {
  display: flex;
  flex-wrap: wrap;
  gap: 14px;
  align-items: flex-end;
  justify-content: space-between;
  margin-bottom: 20px;
}
.stamps-title {
  margin: 0;
  font-family: "Source Han Serif SC", "Noto Serif SC", "Songti SC", Georgia, serif;
  font-size: 28px;
  font-weight: 700;
}
.stamps-lead {
  margin: 8px 0 0;
  font-size: 14px;
  color: rgba(44, 36, 28, 0.62);
}
.header-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  align-items: center;
}
.search-input {
  width: min(240px, 70vw);
}
.batch-bar {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin: -6px 0 14px;
  padding: 10px 14px;
  border-radius: 8px;
  background: rgba(255, 255, 255, 0.55);
  border: 1px solid rgba(90, 68, 48, 0.12);
}
.stamps-body {
  min-height: 240px;
}
.stamps-empty {
  padding: 72px 16px;
  text-align: center;
  color: rgba(44, 36, 28, 0.55);
  p {
    margin: 0;
  }
  .hint {
    margin-top: 8px;
    font-size: 13px;
  }
}
.stamp-grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(156px, 1fr));
  gap: 18px 14px;
}
.stamp-tile {
  appearance: none;
  border: none;
  background: transparent;
  padding: 0;
  text-align: left;
  cursor: pointer;
  color: inherit;
  position: relative;
  &:hover .stamp-frame {
    transform: translateY(-3px);
  }
  &.is-selected .stamp-frame img {
    outline: 2px solid #c45c26;
    outline-offset: 2px;
  }
  &.is-select-mode:hover .stamp-frame {
    transform: none;
  }
}
.tile-check {
  position: absolute;
  z-index: 2;
  top: 10px;
  left: 10px;
  width: 28px;
  height: 28px;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 6px;
  background: rgba(255, 255, 255, 0.92);
  box-shadow: 0 2px 8px rgba(40, 28, 16, 0.12);
}
.stamp-frame {
  /* 只展示抠好的票面，不要底板/边框/棋盘衬底 */
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 120px;
  background: transparent;
  border: none;
  box-shadow: none;
  padding: 0;
  outline: none;
  transition: transform 0.18s ease;
  img {
    width: auto;
    max-width: 100%;
    height: auto;
    max-height: 200px;
    object-fit: contain;
    display: block;
    background: transparent;
    filter: none;
  }
}
.stamp-caption {
  display: flex;
  flex-direction: column;
  gap: 2px;
  margin-top: 8px;
  .name {
    font-size: 13px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .meta {
    font-size: 12px;
    color: rgba(44, 36, 28, 0.5);
  }
}
.tile-ops {
  display: flex;
  gap: 4px;
  margin-top: 2px;
  opacity: 0.75;
}
.crop-dialog {
  display: grid;
  grid-template-columns: 1.35fr 0.9fr;
  gap: 16px;
  align-items: start;
}
.crop-side {
  display: flex;
  flex-direction: column;
  gap: 12px;
  min-width: 0;
}
.preview-wrap {
  min-height: 200px;
  max-height: 280px;
  /* 深色实底：只衬透明区域，不要棋盘/米色边条 */
  background: #1a1816;
  border-radius: 8px;
  display: flex;
  align-items: center;
  justify-content: center;
  overflow: hidden;
  padding: 16px;
}
.preview-img {
  max-width: 100%;
  max-height: 248px;
  object-fit: contain;
  border-radius: 0;
  box-shadow: none;
  background: transparent;
  display: block;
}
.preview-empty {
  margin: 0;
  color: rgba(255, 255, 255, 0.55);
  font-size: 13px;
}
.crop-hint {
  margin: 0;
  font-size: 12px;
  line-height: 1.5;
  color: rgba(44, 36, 28, 0.55);
}
.dialog-foot {
  display: flex;
  width: 100%;
  align-items: center;
  justify-content: flex-end;
  gap: 8px;
}
.queue-tip {
  margin-right: auto;
  font-size: 12px;
  color: rgba(44, 36, 28, 0.55);
}
@media (max-width: 900px) {
  .crop-dialog {
    grid-template-columns: 1fr;
  }
  .preview-wrap {
    min-height: 180px;
    max-height: 220px;
  }
  .preview-img {
    max-height: 200px;
  }
  .stamps-title {
    font-size: 22px;
  }
}
</style>

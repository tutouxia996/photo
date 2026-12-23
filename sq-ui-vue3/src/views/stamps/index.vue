<template>
  <div class="stamps-page">
    <header class="stamps-header">
      <div>
        <h1 class="stamps-title">我的邮票</h1>
        <p class="stamps-lead">黑底拍摄、一图一票；自动抠出齿孔边缘并矫正后入库，点击可立体查看</p>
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
        <p class="hint">请用黑色背景拍摄单枚邮票后上传，系统会抠出齿孔轮廓</p>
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
          @change="onQuadChanged"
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
            </el-form-item>
            <p class="crop-hint">
              请黑底拍摄单枚邮票。左侧可拖四角微调，右侧为透明抠图预览。
              <template v-if="currentCrop?.detectEngine">
                （{{ currentCrop.detectEngine.startsWith('local') ? '本地识别' : '模型检测' }}）
              </template>
              确认后入库，原图单独保留。
            </p>
          </el-form>
        </div>
      </div>
      <template #footer>
        <span class="dialog-foot">
          <span v-if="cropQueue.length > 1" class="queue-tip">
            队列 {{ cropIndex + 1 }} / {{ cropQueue.length }}
          </span>
          <el-button @click="skipCurrent">跳过</el-button>
          <el-button type="primary" :loading="saving || warping" :disabled="!currentCrop?.blob" @click="confirmCurrent">
            确认入库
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
import { computed, onMounted, onUnmounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import { getToken } from '@/utils/auth'
import { isExternal } from '@/utils/validate'
import { addMyStamp, listMyStamps, removeMyStamp, updateMyStamp } from '@/api/stamps/mine'
import { applyManualQuadCrop, autoCropStamps, revokeCropPreview } from '@/utils/stampAutoCrop'
import StampInspect from '@/components/StampInspect/index.vue'
import StampQuadEditor from '@/components/StampQuadEditor/index.vue'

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
    // 约定一图一票：只取第一枚
    item.crop = items[0]
    currentCrop.value = items[0]
    draftTitle.value = queueItemTitle(item)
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
  if (!item) return
  if (item.crop) {
    revokeCropPreview(item.crop)
    item.crop = null
  }
  await runAutoDetect()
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

async function confirmCurrent() {
  if (!currentCrop.value?.blob && !currentCrop.value?.editQuad) {
    ElMessage.warning('请等待自动识别完成')
    return
  }
  saving.value = true
  try {
    const done = currentCrop.value
    const origFile = currentFile.value
    // 仅当用户拖过四角时，按框选做高分辨率透视矫正；未改动则保留自动识别结果
    if (origFile && done.manualCorrected && done.editQuad?.length === 4) {
      warping.value = true
      try {
        const hi = await applyManualQuadCrop(origFile, done.editQuad, { maxEdge: 3200 })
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
      } finally {
        warping.value = false
      }
    }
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
    await addMyStamp({
      title: draftTitle.value || '未命名邮票',
      catalogNo: draftCatalog.value || '',
      issueYear: draftYear.value || null,
      imageUrl: uploaded.fileName || uploaded.url,
      thumbUrl: uploaded.fileName || uploaded.url,
      originalUrl,
      width: done.width,
      height: done.height
    })
    ElMessage.success(done.manualCorrected ? '已入库（手动框选矫正 + 原图已保留）' : '已入库（原图已保留）')
    revokeCropPreview(done)
    const item = cropQueue.value[cropIndex.value]
    if (item) item.crop = null
    currentCrop.value = null
    await openCropAt(cropIndex.value + 1)
  } catch (e) {
    if (e?.message) ElMessage.error(e.message)
  } finally {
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
    box-shadow: 0 14px 28px rgba(40, 28, 16, 0.18);
  }
  &.is-selected .stamp-frame {
    outline: 2px solid #c45c26;
    outline-offset: -2px;
    box-shadow: 0 0 0 3px rgba(196, 92, 38, 0.22);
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
  display: block;
  background:
    linear-gradient(45deg, #e8e0d4 25%, transparent 25%),
    linear-gradient(-45deg, #e8e0d4 25%, transparent 25%),
    linear-gradient(45deg, transparent 75%, #e8e0d4 75%),
    linear-gradient(-45deg, transparent 75%, #e8e0d4 75%);
  background-size: 12px 12px;
  background-position: 0 0, 0 6px, 6px -6px, -6px 0;
  background-color: #f3ebe0;
  border: none;
  box-shadow: 0 4px 14px rgba(40, 28, 16, 0.1);
  transition: transform 0.18s ease, box-shadow 0.18s ease;
  aspect-ratio: 4 / 5;
  overflow: hidden;
  padding: 10px;
  img {
    width: 100%;
    height: 100%;
    object-fit: contain;
    display: block;
    background: transparent;
    filter: drop-shadow(0 2px 6px rgba(40, 28, 16, 0.18));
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
  background-color: #2a2622;
  background-image:
    linear-gradient(45deg, #3a342e 25%, transparent 25%),
    linear-gradient(-45deg, #3a342e 25%, transparent 25%),
    linear-gradient(45deg, transparent 75%, #3a342e 75%),
    linear-gradient(-45deg, transparent 75%, #3a342e 75%);
  background-size: 16px 16px;
  background-position: 0 0, 0 8px, 8px -8px, -8px 0;
  border-radius: 8px;
  display: flex;
  align-items: center;
  justify-content: center;
  overflow: hidden;
  padding: 12px;
}
.preview-img {
  max-width: 100%;
  max-height: 250px;
  object-fit: contain;
  border-radius: 4px;
  box-shadow: 0 8px 24px rgba(0, 0, 0, 0.35);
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

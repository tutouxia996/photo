<template>
  <div class="stamps-page">
    <header class="stamps-header">
      <p class="stamps-lead">黑底拍摄可一图多票；详情在票背，右键可编辑或删除</p>
      <div class="header-actions">
        <el-input
          v-model="keyword"
          clearable
          class="search-input"
          placeholder="搜索标题 / 志号"
          @keyup.enter="loadList"
        />
        <el-select v-model="filterSetKey" class="filter-select" placeholder="套票筛选">
          <el-option label="全部" value="all" />
          <el-option label="未分组" value="ungrouped" />
          <el-option
            v-for="s in setList"
            :key="s.setId"
            :label="`${s.title}（${s.stampCount || 0}）`"
            :value="String(s.setId)"
          />
        </el-select>
        <el-select v-model="sortKey" class="sort-select" placeholder="排序">
          <el-option label="最新" value="id" />
          <el-option label="按套" value="set" />
          <el-option label="按年份" value="year" />
        </el-select>
        <el-button type="primary" @click="loadList">查询</el-button>
        <el-button @click="resetFilters">重置</el-button>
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
      <div class="batch-ops">
        <el-button :disabled="!selectedIds.length" :loading="batchAssigning" @click="openAssignDialog">
          归入套票
        </el-button>
        <el-button type="danger" :disabled="!selectedIds.length" :loading="batchRemoving" @click="onBatchRemove">
          删除所选
        </el-button>
      </div>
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
          :title="item.title || '邮票'"
          @click="onTileClick(item)"
          @contextmenu.prevent="onTileContextMenu(item, $event)"
        >
          <span v-if="selectMode" class="tile-check" @click.stop>
            <el-checkbox
              :model-value="selectedIds.includes(item.stampId)"
              @change="(v) => toggleSelect(item.stampId, v)"
            />
          </span>
          <span class="stamp-frame">
            <img :src="mediaUrl(item.thumbUrl || item.imageUrl)" :alt="item.title || '邮票'" loading="lazy" />
          </span>
        </button>
      </div>
    </div>

    <Teleport to="body">
      <div
        v-if="ctxMenu.visible"
        class="stamp-ctx-mask"
        @click="closeCtxMenu"
        @contextmenu.prevent="closeCtxMenu"
      >
        <div
          class="stamp-ctx-menu"
          :style="{ left: ctxMenu.x + 'px', top: ctxMenu.y + 'px' }"
          @click.stop
        >
          <button type="button" class="ctx-item" @click="onCtxEdit">编辑</button>
          <button type="button" class="ctx-item is-danger" @click="onCtxRemove">删除</button>
        </div>
      </div>
    </Teleport>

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
            <el-form-item v-if="readyCropCount > 1" label="套票名">
              <el-input v-model="draftSetTitle" placeholder="多枚入库将归入此套；可空则用文件名" />
            </el-form-item>
            <el-form-item label="标题">
              <el-input v-model="draftTitle" placeholder="本枚票名" />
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
            <el-form-item label="朝向">
              <div class="orient-btns">
                <el-button :disabled="!currentCrop?.previewUrl" :loading="warping" @click="rotatePreview(-1)">
                  逆时针 90°
                </el-button>
                <el-button :disabled="!currentCrop?.previewUrl" :loading="warping" @click="rotatePreview(1)">
                  顺时针 90°
                </el-button>
                <el-button :disabled="!currentCrop?.previewUrl" :loading="warping" @click="rotatePreview(2)">
                  旋转 180°
                </el-button>
              </div>
            </el-form-item>
            <p class="crop-hint">
              多选后请用底部「上一张 / 下一张」逐张调框选和朝向，全部核对完再点「全部入库」。
              同一张图里的多枚可点左侧黄框切换。
              <template v-if="currentCrop?.detectEngine">
                （{{ currentCrop.detectEngine.startsWith('local') ? '本地识别' : '模型检测' }}）
              </template>
              <template v-if="sameFileQuads.length > 1">
                （本图共 {{ sameFileQuads.length }} 枚）
              </template>
            </p>
          </el-form>
        </div>
      </div>
      <template #footer>
        <span class="dialog-foot">
          <span class="queue-nav" v-if="queueSize > 1">
            <el-button :disabled="!canGoPrev || detecting || saving" @click="goQueue(-1)">上一张</el-button>
            <span class="queue-tip">{{ queuePosLabel }}</span>
            <el-button :disabled="!canGoNext || detecting || saving" type="primary" plain @click="goQueue(1)">
              下一张
            </el-button>
          </span>
          <span v-else-if="readyCropCount + pendingDetectCount > 1" class="queue-tip">
            将入库 {{ readyCropCount + pendingDetectCount }} 枚
          </span>
          <span class="dialog-foot-spacer" />
          <el-button @click="cropVisible = false">取消</el-button>
          <el-button
            type="primary"
            :loading="saving || warping || detecting"
            :disabled="!readyCropCount && !pendingDetectCount"
            @click="confirmAll"
          >
            {{ confirmLabel }}
          </el-button>
        </span>
      </template>
    </el-dialog>

    <el-dialog v-model="editVisible" title="编辑邮票" width="480px" destroy-on-close>
      <el-form label-width="72px">
        <el-form-item label="标题">
          <el-input v-model="editForm.title" />
        </el-form-item>
        <el-form-item label="套票">
          <div class="set-edit-row">
            <el-select v-model="editForm.setId" clearable placeholder="未分组" class="set-edit-select">
              <el-option
                v-for="s in setList"
                :key="s.setId"
                :label="s.title"
                :value="s.setId"
              />
            </el-select>
            <el-button @click="promptCreateSetForEdit">新建套</el-button>
          </div>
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
        <el-form-item label="材质">
          <div class="fx-edit-row">
            <el-checkbox v-model="editForm.fxGloss">反光</el-checkbox>
            <el-checkbox v-model="editForm.fxEmboss">轻微凹凸</el-checkbox>
            <el-checkbox v-model="editForm.fxPin">针打微孔</el-checkbox>
          </div>
          <p class="fx-edit-hint">默认全关；按邮票实际质感自行勾选。</p>
        </el-form-item>
        <template v-if="editForm.fxPin">
          <el-form-item label="微孔内容">
            <el-input
              v-model="editForm.pinText"
              maxlength="32"
              show-word-limit
              placeholder="例如：中国邮政 / 志号文字"
            />
            <p class="fx-edit-hint">票面斜向针打显示的文字；紫外灯下更明显。</p>
          </el-form-item>
          <el-form-item label="斜向角度">
            <div class="pin-cfg-row">
              <el-slider v-model="editForm.pinAngle" :min="12" :max="75" :step="1" show-input />
            </div>
          </el-form-item>
          <el-form-item label="微孔疏密">
            <div class="pin-cfg-row">
              <el-slider v-model="editForm.pinDensity" :min="0.15" :max="1" :step="0.01" :format-tooltip="formatPinDensity" />
            </div>
          </el-form-item>
          <el-form-item label="相位偏移">
            <div class="pin-cfg-row">
              <el-slider v-model="editForm.pinPhase" :min="0" :max="0.99" :step="0.01" />
            </div>
          </el-form-item>
        </template>
      </el-form>
      <template #footer>
        <el-button @click="editVisible = false">取消</el-button>
        <el-button type="primary" :loading="saving" @click="saveEdit">保存</el-button>
      </template>
    </el-dialog>

    <el-dialog v-model="assignVisible" title="归入套票" width="420px" destroy-on-close>
      <el-form label-width="88px">
        <el-form-item label="选择套票">
          <el-select
            v-model="assignSetId"
            clearable
            filterable
            :placeholder="setList.length ? '选择已有套票，或留空移出分组' : '暂无套票，请先新建'"
            class="assign-select"
          >
            <el-option
              v-for="s in setList"
              :key="s.setId"
              :label="`${s.title}（${s.stampCount || 0}）`"
              :value="s.setId"
            />
          </el-select>
        </el-form-item>
        <el-form-item label="新建套票">
          <div class="set-edit-row">
            <el-input v-model="assignNewTitle" placeholder="例如：T46 庚申年" clearable @keyup.enter="createSetForAssign" />
            <el-button type="primary" :loading="assignCreating" :disabled="!assignNewTitle.trim()" @click="createSetForAssign">
              创建并选中
            </el-button>
          </div>
        </el-form-item>
        <p class="assign-hint">
          将把已选 {{ selectedIds.length }} 枚归入所选套票。
          若还没有套，先在上方新建；不选套票点确定则移出分组。
        </p>
      </el-form>
      <template #footer>
        <el-button @click="assignVisible = false">取消</el-button>
        <el-button type="primary" :loading="batchAssigning" @click="confirmAssign">确定</el-button>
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
import {
  addMyStamp,
  addMyStampSet,
  assignStampsToSet,
  listMyStampSets,
  listMyStamps,
  removeMyStamp,
  updateMyStamp
} from '@/api/stamps/mine'
import { defaultPinCfg, normalizePinCfg, serializePinCfg } from '@/utils/stampCard3d'
import {
  applyManualQuadCrop,
  autoCropStamps,
  normalizeCropBlob,
  revokeCropPreview,
  rotateCropResult
} from '@/utils/stampAutoCrop'
import StampQuadEditor from '@/components/StampQuadEditor/index.vue'

// 3D 查看依赖 three；勿同步引入，否则 Vite deps 缓存异常时整页路由加载失败
const StampInspect = defineAsyncComponent(() => import('@/components/StampInspect/index.vue'))

const list = ref([])
const setList = ref([])
const loading = ref(false)
const keyword = ref('')
const filterSetKey = ref('all')
const sortKey = ref('id')
const fileInputRef = ref(null)
const selectMode = ref(false)
const selectedIds = ref([])
const batchRemoving = ref(false)
const batchAssigning = ref(false)
const assignVisible = ref(false)
const assignSetId = ref(null)
const assignNewTitle = ref('')
const assignCreating = ref(false)
const ctxMenu = reactive({
  visible: false,
  x: 0,
  y: 0,
  item: null
})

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
/** 队列中尚未识别的原图数（多选上传时常见） */
const pendingDetectCount = computed(
  () => cropQueue.value.filter((x) => x?.file && !x?.crop).length
)
const confirmLabel = computed(() => {
  const ready = readyCropCount.value
  const pending = pendingDetectCount.value
  if (pending > 0 && ready + pending > 1) {
    return `全部入库（${ready + pending}）`
  }
  if (ready > 1) return `全部入库（${ready}）`
  return '确认入库'
})
const queueSize = computed(() => cropQueue.value.length)
const queuePosLabel = computed(() => {
  const n = queueSize.value
  if (n <= 1) return ''
  return `第 ${cropIndex.value + 1} / ${n} 张`
})
const canGoPrev = computed(() => cropIndex.value > 0)
const canGoNext = computed(() => cropIndex.value < cropQueue.value.length - 1)

const cropVisible = ref(false)
const detecting = ref(false)
const warping = ref(false)
const cropQueue = ref([])
const cropIndex = ref(0)
const currentCrop = ref(null)
const currentFile = ref(null)
const sourcePreviewUrl = ref('')
const draftTitle = ref('')
const draftSetTitle = ref('')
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
  remark: '',
  setId: null,
  fxGloss: false,
  fxEmboss: false,
  fxPin: false,
  pinText: defaultPinCfg().text,
  pinAngle: defaultPinCfg().angle,
  pinDensity: defaultPinCfg().density,
  pinPhase: defaultPinCfg().phase,
  _hadSet: false
})

function formatPinDensity(v) {
  return `${Math.round(Number(v) * 100)}%`
}

const inspectStamp = ref(null)

onMounted(() => {
  loadSets()
  loadList()
  window.addEventListener('scroll', closeCtxMenu, true)
  window.addEventListener('keydown', onCtxKeydown)
})

onUnmounted(() => {
  resetCropQueue()
  window.removeEventListener('scroll', closeCtxMenu, true)
  window.removeEventListener('keydown', onCtxKeydown)
})

function mediaUrl(path) {
  if (!path) return ''
  if (isExternal(path) || path.startsWith('blob:') || path.startsWith('data:')) return path
  return import.meta.env.VITE_APP_BASE_API + path
}

function closeCtxMenu() {
  ctxMenu.visible = false
  ctxMenu.item = null
}

function onCtxKeydown(e) {
  if (e.key === 'Escape') closeCtxMenu()
}

function onTileContextMenu(item, e) {
  if (selectMode.value) return
  const pad = 8
  const menuW = 128
  const menuH = 84
  let x = e.clientX
  let y = e.clientY
  if (x + menuW + pad > window.innerWidth) x = Math.max(pad, window.innerWidth - menuW - pad)
  if (y + menuH + pad > window.innerHeight) y = Math.max(pad, window.innerHeight - menuH - pad)
  ctxMenu.item = item
  ctxMenu.x = x
  ctxMenu.y = y
  ctxMenu.visible = true
}

function onCtxEdit() {
  const item = ctxMenu.item
  closeCtxMenu()
  if (item) editMeta(item)
}

function onCtxRemove() {
  const item = ctxMenu.item
  closeCtxMenu()
  if (item) onRemove(item)
}

async function loadSets() {
  try {
    const res = await listMyStampSets()
    setList.value = res.data || []
  } catch (e) {
    setList.value = []
    console.warn('加载套票列表失败', e)
  }
}

function resetFilters() {
  keyword.value = ''
  filterSetKey.value = 'all'
  sortKey.value = 'id'
  loadList()
}

async function loadList() {
  loading.value = true
  try {
    const params = {
      q: keyword.value || undefined,
      sort: sortKey.value || 'id'
    }
    if (filterSetKey.value === 'ungrouped') {
      params.ungrouped = true
    } else if (filterSetKey.value && filterSetKey.value !== 'all') {
      params.setId = Number(filterSetKey.value)
    }
    const res = await listMyStamps(params)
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
  if (files.length > 1) {
    ElMessage.info(`已选 ${files.length} 张，请逐张核对后再全部入库`)
  }
  await openCropAt(0)
}

/** 多选队列：上一张 / 下一张（未识别的会自动识别） */
async function goQueue(delta) {
  if (detecting.value || saving.value) return
  stashCurrentDraft()
  const next = cropIndex.value + delta
  if (next < 0 || next >= cropQueue.value.length) return
  await openCropAt(next)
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

/** 从 blob 重建预览，避免切队列时 blob URL 被误 revoke 后裂图 */
function reviveCropPreview(crop) {
  if (!crop?.blob) return false
  if (crop.previewUrl) {
    try {
      URL.revokeObjectURL(crop.previewUrl)
    } catch (_) {
      /* ignore */
    }
  }
  crop.previewUrl = URL.createObjectURL(crop.blob)
  return true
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
  loadItemDraft(item)
  cropVisible.value = true
  if (item.crop) {
    // 只切换引用，绝不 revoke 其它队列项
    currentCrop.value = item.crop
    detecting.value = false
    if (item.crop.blob) {
      reviveCropPreview(item.crop)
    } else if (item.crop.editQuad?.length === 4) {
      await applyQuadPreview(item.crop.editQuad)
    }
    return
  }
  await runAutoDetect()
}

/**
 * 识别队列某一项；一图多枚时会拆成多条。
 * @returns {number} 本项拆出的枚数
 */
async function detectQueueItemAt(qIndex, { silent = false } = {}) {
  const item = cropQueue.value[qIndex]
  if (!item?.file) return 0
  if (item.crop?.blob || item.crop?.editQuad?.length === 4) return 1

  const { items } = await autoCropStamps(item.file)
  if (!items?.length) throw new Error(`未识别到票面：${item.file.name || '未命名'}`)

  if (items.length === 1) {
    item.crop = items[0]
    if (!item.draftTitle) item.draftTitle = queueItemTitle(item)
    return 1
  }

  const expanded = items.map((crop, i) => ({
    file: item.file,
    crop,
    draftTitle: item.draftTitle || undefined,
    draftCatalog: item.draftCatalog,
    draftYear: item.draftYear
  }))
  // 补默认标题
  expanded.forEach((row, i) => {
    if (!row.draftTitle) row.draftTitle = queueItemTitle(row)
  })
  cropQueue.value.splice(qIndex, 1, ...expanded)
  if (!silent) {
    ElMessage.success(`识别到 ${items.length} 枚，请拖四角核对后入库`)
  }
  return items.length
}

async function runAutoDetect() {
  const qIndex = cropIndex.value
  const item = cropQueue.value[qIndex]
  if (!item?.file) return
  // 切换识别时不要 revoke 当前预览：它可能属于队列里另一张还要回来看
  currentCrop.value = null
  ensureSourcePreview(item.file)
  detecting.value = true
  try {
    await detectQueueItemAt(qIndex)
    const cur = cropQueue.value[cropIndex.value]
    currentCrop.value = cur?.crop || null
    if (cur) {
      draftTitle.value = cur.draftTitle || queueItemTitle(cur)
      draftCatalog.value = cur.draftCatalog || ''
      draftYear.value = cur.draftYear ?? undefined
    }
  } catch (err) {
    ElMessage.error(err?.message || '自动识别失败，请换一张更清晰的票面图')
    currentCrop.value = null
  } finally {
    detecting.value = false
  }
}

/** 多选上传时：把队列里还没识别的原图全部跑完再入库 */
async function ensureAllQueueDetected() {
  detecting.value = true
  try {
    let i = 0
    while (i < cropQueue.value.length) {
      const item = cropQueue.value[i]
      if (!item?.file) {
        i++
        continue
      }
      if (item.crop?.blob || item.crop?.editQuad?.length === 4) {
        i++
        continue
      }
      const n = await detectQueueItemAt(i, { silent: true })
      // 一图多枚会拉长队列，从下一项继续
      i += Math.max(1, n)
    }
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
  if (item.crop?.blob) {
    reviveCropPreview(item.crop)
  } else if (item.crop?.editQuad?.length === 4) {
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
  draftSetTitle.value = ''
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

async function rotatePreview(turnsCW) {
  const crop = currentCrop.value
  if (!crop?.previewUrl && !crop?.blob) return
  warping.value = true
  try {
    await rotateCropResult(crop, turnsCW)
  } catch (e) {
    ElMessage.warning(e?.message || '旋转失败')
  } finally {
    warping.value = false
  }
}

async function prepareCropBlob(file, done) {
  // 手动旋转过的票面直接入库，不再按四角重算（否则会丢掉朝向）
  if (!done.orientationFixed && file && done.manualCorrected && done.editQuad?.length === 4) {
    const hi = await applyManualQuadCrop(file, done.editQuad, { maxEdge: 3200, longEdge: 1600 })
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
  if (!done.orientationFixed && !done.blob && done.editQuad?.length === 4 && file) {
    const hi = await applyManualQuadCrop(file, done.editQuad, { maxEdge: 3200, longEdge: 1600 })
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
  // 服务端/本地裁切统一长边，列表与详情视觉规格一致
  const norm = await normalizeCropBlob(done.blob, { longEdge: 1600 })
  if (norm?.blob && norm.previewUrl) {
    if (done.previewUrl) URL.revokeObjectURL(done.previewUrl)
    done.blob = norm.blob
    done.previewUrl = norm.previewUrl
    done.width = norm.width
    done.height = norm.height
    done.hasTransparent = !!norm.hasTransparent
    if (norm.hasTransparent && done.sourceName && !/\.png$/i.test(done.sourceName)) {
      done.sourceName = done.sourceName.replace(/\.[^.]+$/, '') + '.png'
    }
  } else if (norm?.blob) {
    done.blob = norm.blob
    done.width = norm.width
    done.height = norm.height
  }
}

async function saveQueueItem(item, setCtx) {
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
  const payload = {
    title,
    catalogNo: item.draftCatalog || '',
    issueYear: item.draftYear || null,
    imageUrl: uploaded.fileName || uploaded.url,
    thumbUrl: uploaded.fileName || uploaded.url,
    originalUrl,
    width: done.width,
    height: done.height
  }
  if (setCtx?.setId) {
    payload.setId = setCtx.setId
    payload.sortInSet = setCtx.nextSort()
  }
  await addMyStamp(payload)
  revokeCropPreview(done)
  item.crop = null
}

function resolveBatchSetTitle(pending) {
  const named = (draftSetTitle.value || '').trim()
  if (named) return named
  const first = pending[0]
  const base = (first?.file?.name || first?.crop?.sourceName || '').replace(/\.[^.]+$/, '')
  return base || '未命名套票'
}

/** 一次入库队列中全部票面（含多选尚未识别的原图） */
async function confirmAll() {
  stashCurrentDraft()
  saving.value = true
  warping.value = true
  let ok = 0
  try {
    // 多选文件时原先只识别了第一张；入库前补跑其余
    if (pendingDetectCount.value > 0) {
      ElMessage.info(`正在识别剩余 ${pendingDetectCount.value} 张原图…`)
      await ensureAllQueueDetected()
    }

    const pending = cropQueue.value.filter((x) => x?.crop?.blob || x?.crop?.editQuad?.length === 4)
    if (!pending.length) {
      ElMessage.warning('没有可入库的票面，请先完成识别')
      return
    }

    let setCtx = null
    if (pending.length > 1) {
      const created = await addMyStampSet({ title: resolveBatchSetTitle(pending) })
      const setId = created?.data?.setId
      if (!setId) throw new Error('创建套票失败')
      let sort = 0
      setCtx = {
        setId,
        nextSort() {
          sort += 1
          return sort
        }
      }
    }
    for (const item of pending) {
      await saveQueueItem(item, setCtx)
      ok++
    }
    ElMessage.success(ok > 1 ? `已全部入库 ${ok} 枚（已成套）` : '已入库（原图已保留）')
    cropVisible.value = false
    resetCropQueue()
    draftSetTitle.value = ''
    await loadSets()
    await loadList()
  } catch (e) {
    if (e?.message) ElMessage.error(ok ? `已入库 ${ok} 枚后失败：${e.message}` : e.message)
    await loadSets()
    await loadList()
  } finally {
    warping.value = false
    saving.value = false
    detecting.value = false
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
  editForm.setId = item.setId || null
  editForm.fxGloss = item.fxGloss === '1' || item.fxGloss === 1
  editForm.fxEmboss = item.fxEmboss === '1' || item.fxEmboss === 1
  editForm.fxPin = item.fxPin === '1' || item.fxPin === 1
  const pin = normalizePinCfg(item.fxPinCfg)
  editForm.pinText = pin.text
  editForm.pinAngle = pin.angle
  editForm.pinDensity = pin.density
  editForm.pinPhase = pin.phase
  editForm._hadSet = !!item.setId
  editVisible.value = true
}

async function promptCreateSetForEdit() {
  try {
    const { value } = await ElMessageBox.prompt('输入套票名称', '新建套票', {
      confirmButtonText: '创建',
      cancelButtonText: '取消',
      inputPattern: /\S+/,
      inputErrorMessage: '请填写套名'
    })
    const res = await addMyStampSet({ title: String(value).trim() })
    const created = res?.data
    await loadSets()
    if (created?.setId) editForm.setId = created.setId
    ElMessage.success('已创建套票')
  } catch {
    /* cancel */
  }
}

async function saveEdit() {
  saving.value = true
  try {
    const payload = {
      stampId: editForm.stampId,
      title: editForm.title,
      catalogNo: editForm.catalogNo,
      issueYear: editForm.issueYear,
      remark: editForm.remark,
      fxGloss: editForm.fxGloss ? '1' : '0',
      fxEmboss: editForm.fxEmboss ? '1' : '0',
      fxPin: editForm.fxPin ? '1' : '0',
      fxPinCfg: editForm.fxPin
        ? serializePinCfg({
            text: editForm.pinText,
            angle: editForm.pinAngle,
            density: editForm.pinDensity,
            phase: editForm.pinPhase
          })
        : ''
    }
    if (editForm.setId) {
      payload.setId = editForm.setId
    } else if (editForm._hadSet) {
      payload.clearSet = true
    }
    await updateMyStamp(payload)
    ElMessage.success('已保存')
    editVisible.value = false
    await loadSets()
    await loadList()
  } finally {
    saving.value = false
  }
}

async function openAssignDialog() {
  assignSetId.value = null
  assignNewTitle.value = ''
  assignVisible.value = true
  await loadSets()
}

async function createSetForAssign() {
  const title = assignNewTitle.value.trim()
  if (!title) return
  assignCreating.value = true
  try {
    const res = await addMyStampSet({ title })
    await loadSets()
    if (res?.data?.setId) assignSetId.value = res.data.setId
    assignNewTitle.value = ''
    ElMessage.success('已创建套票')
  } finally {
    assignCreating.value = false
  }
}

async function confirmAssign() {
  const ids = [...selectedIds.value]
  if (!ids.length) return
  batchAssigning.value = true
  try {
    await assignStampsToSet(ids, assignSetId.value || null)
    ElMessage.success(assignSetId.value ? '已归入套票' : '已移出套票')
    assignVisible.value = false
    selectedIds.value = []
    selectMode.value = false
    await loadSets()
    await loadList()
  } finally {
    batchAssigning.value = false
  }
}

async function onRemove(item) {
  try {
    await ElMessageBox.confirm(`删除「${item.title || '未命名'}」？`, '提示', { type: 'warning' })
    await removeMyStamp(item.stampId)
    ElMessage.success('已删除')
    await loadSets()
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
    await loadSets()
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
  background: #fff;
  color: #303133;
}
.stamps-header {
  display: flex;
  flex-wrap: wrap;
  gap: 12px;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 20px;
}
.stamps-lead {
  margin: 0;
  font-size: 14px;
  color: #909399;
}
.header-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  align-items: center;
}
.search-input {
  width: min(200px, 60vw);
}
.filter-select,
.sort-select {
  width: 140px;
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
  background: #f5f7fa;
  border: 1px solid #ebeef5;
}
.batch-ops {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}
.set-edit-row {
  display: flex;
  gap: 8px;
  width: 100%;
  align-items: center;
}
.fx-edit-row {
  display: flex;
  flex-wrap: wrap;
  gap: 4px 16px;
}
.fx-edit-hint {
  margin: 6px 0 0;
  font-size: 12px;
  color: #909399;
  line-height: 1.4;
}
.pin-cfg-row {
  width: 100%;
  padding-right: 4px;
}
.set-edit-select,
.assign-select {
  flex: 1;
  min-width: 0;
}
.assign-hint {
  margin: 0;
  font-size: 12px;
  color: #909399;
  line-height: 1.5;
}
.stamps-body {
  min-height: 240px;
}
.stamps-empty {
  padding: 72px 16px;
  text-align: center;
  color: #909399;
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
  /* 固定列宽，避免远近拍摄像素差导致列表里有大有小 */
  grid-template-columns: repeat(auto-fill, minmax(152px, 1fr));
  gap: 18px 14px;
  align-items: stretch;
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
  width: 100%;
  &:hover .stamp-frame {
    transform: translateY(-3px);
  }
  &.is-selected .stamp-frame img {
    outline: 2px solid var(--el-color-primary, #409eff);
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
  background: rgba(255, 255, 255, 0.96);
  box-shadow: 0 2px 8px rgba(0, 0, 0, 0.08);
}
.stamp-frame {
  /* 统一票槽：同规格票在列表里视觉大小一致，远近拍摄不再影响展示尺寸 */
  display: flex;
  align-items: center;
  justify-content: center;
  width: 100%;
  aspect-ratio: 3 / 4;
  min-height: 0;
  background: transparent;
  border: none;
  box-shadow: none;
  padding: 8px;
  box-sizing: border-box;
  outline: none;
  transition: transform 0.18s ease;
  img {
    width: auto;
    height: auto;
    max-width: 100%;
    max-height: 100%;
    object-fit: contain;
    object-position: center;
    display: block;
    background: transparent;
  }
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
  color: #909399;
}
.orient-btns {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  width: 100%;
}
.dialog-foot {
  display: flex;
  width: 100%;
  align-items: center;
  justify-content: flex-end;
  gap: 8px;
  flex-wrap: wrap;
}
.dialog-foot-spacer {
  flex: 1;
  min-width: 8px;
}
.queue-nav {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  margin-right: auto;
}
.queue-tip {
  font-size: 12px;
  color: #909399;
  white-space: nowrap;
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
}
</style>

<style lang="scss">
/* Teleport 到 body：不走 scoped */
.stamp-ctx-mask {
  position: fixed;
  inset: 0;
  z-index: 4100;
}
.stamp-ctx-menu {
  position: fixed;
  min-width: 120px;
  padding: 6px;
  border-radius: 8px;
  background: #fff;
  border: 1px solid #ebeef5;
  box-shadow: 0 8px 24px rgba(0, 0, 0, 0.12);
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.stamp-ctx-menu .ctx-item {
  appearance: none;
  border: none;
  background: transparent;
  text-align: left;
  padding: 8px 12px;
  border-radius: 6px;
  font-size: 13px;
  color: #303133;
  cursor: pointer;
  &:hover {
    background: #f5f7fa;
  }
  &.is-danger {
    color: #f56c6c;
  }
}
</style>

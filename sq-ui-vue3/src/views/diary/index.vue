<template>
  <div ref="diaryPageRef" class="diary-page" @contextmenu.prevent>
    <header class="diary-header">
      <button type="button" class="back-btn" title="返回" @click="goBack">
        <el-icon :size="20"><ArrowLeft /></el-icon>
      </button>

      <div class="tool-bar" role="toolbar" aria-label="日记工具">
        <button
          v-for="t in tools"
          :key="t.id"
          type="button"
          class="tool-btn"
          :class="{ active: tool === t.id }"
          :title="t.tip"
          @click="setTool(t.id)"
        >
          {{ t.label }}
        </button>

        <span class="tool-sep" aria-hidden="true" />

        <label class="color-wrap" title="颜色" :class="{ disabled: tool !== 'pen' && tool !== 'text' }">
          <input
            v-model="inkColor"
            type="color"
            class="color-input"
            :disabled="tool !== 'pen' && tool !== 'text'"
          />
        </label>

        <label class="font-wrap" title="字体" :class="{ disabled: tool !== 'text' }">
          <select
            v-model="textFontFamily"
            class="font-select"
            :style="{ fontFamily: textFontCss }"
            :disabled="tool !== 'text'"
          >
            <option
              v-for="f in textFonts"
              :key="f.id"
              :value="f.id"
              :style="{ fontFamily: f.css }"
            >
              {{ f.label }}
            </option>
          </select>
        </label>

        <label class="brush-wrap" title="画笔效果" :class="{ disabled: tool !== 'pen' }">
          <select
            v-model="brushId"
            class="brush-select"
            :disabled="tool !== 'pen'"
          >
            <option v-for="b in brushPresets" :key="b.id" :value="b.id" :title="b.tip">
              {{ b.label }}
            </option>
          </select>
        </label>

        <label class="width-wrap" title="笔粗" :class="{ disabled: tool !== 'pen' }">
          <input
            v-model.number="penWidthUi"
            type="range"
            min="1"
            max="8"
            step="1"
            class="width-input"
            :disabled="tool !== 'pen'"
          />
        </label>

        <span class="tool-sep" aria-hidden="true" />

        <div class="zoom-wrap" title="放大画布 · Ctrl+滚轮 · Ctrl+0 复位">
          <button
            type="button"
            class="tool-btn zoom-btn"
            :disabled="viewZoom <= ZOOM_STEPS[0]"
            @click="zoomOut"
          >
            −
          </button>
          <button type="button" class="tool-btn zoom-label" @click="zoomReset" :title="'当前 ' + zoomPercent + '%'">
            {{ zoomPercent }}%
          </button>
          <button
            type="button"
            class="tool-btn zoom-btn"
            :disabled="viewZoom >= ZOOM_STEPS[ZOOM_STEPS.length - 1]"
            @click="zoomIn"
          >
            +
          </button>
        </div>

        <span class="tool-sep" aria-hidden="true" />

        <el-dropdown trigger="click" :disabled="exporting" @command="onExport">
          <button type="button" class="tool-btn export-btn" :disabled="exporting" title="导出日记">
            {{ exporting ? '导出中…' : '导出' }}
          </button>
          <template #dropdown>
            <el-dropdown-menu>
              <el-dropdown-item command="pdf">导出 PDF</el-dropdown-item>
              <el-dropdown-item command="docx">导出 Word</el-dropdown-item>
            </el-dropdown-menu>
          </template>
        </el-dropdown>
      </div>
    </header>

    <div ref="diaryBodyRef" class="diary-body">
      <HobonichiBook
        v-if="ready"
        ref="bookRef"
        :pages="sheetPages"
        :cover-title="book?.title || '相册日记'"
        :cover-sub="book?.coverSub || 'HOBONICHI STYLE'"
        :year="book?.year || year"
        :tool="tool"
        :ink-color="inkColor"
        :font-family="textFontFamily"
        :pen-width="penWidth"
        :brush-id="brushId"
        :page-contents="pageContents"
        :view-zoom="viewZoom"
        @change="onBookChange"
        @need-pages="onNeedPages"
        @update-content="onUpdateContent"
        @request-import="openMediaPicker"
        @edit-ticket="onEditTicket"
        @text-select="onTextSelect"
      />
      <div v-else class="diary-loading">正在打开日记本…</div>
    </div>

    <DiaryMediaPicker v-model="mediaPickerOpen" @confirm="onMediaConfirm" />
    <TrainTicketEditor
      v-model="ticketEditorOpen"
      :data="ticketEditorData"
      :style-config="ticketEditorStyle"
      @confirm="onTicketEditorConfirm"
    />
  </div>
</template>

<script setup>
import {
  computed,
  defineAsyncComponent,
  getCurrentInstance,
  nextTick,
  onActivated,
  onDeactivated,
  onMounted,
  onUnmounted,
  ref,
  watch
} from 'vue'
import { ArrowLeft } from '@element-plus/icons-vue'
import { ElLoading, ElMessage } from 'element-plus'
import HobonichiBook from '@/components/HobonichiBook/index.vue'
import {
  DIARY_TEXT_FONTS,
  ensureDiaryFonts,
  ensureMediaImage,
  mediaHeightForWidth,
  mediaWidthForPage,
  newId
} from '@/components/HobonichiBook/pageContent.js'
import { BRUSH_PRESETS } from '@/components/HobonichiBook/brushPresets.js'
import { getMineBook } from '@/api/journal/book'
import { useJournalPages } from './composables/useJournalPages.js'
import DiaryMediaPicker from './components/DiaryMediaPicker.vue'

const TrainTicketEditor = defineAsyncComponent(() =>
  import('./components/TrainTicketEditor.vue')
)

defineOptions({ name: 'AlbumDiary' })

const { proxy } = getCurrentInstance()

const year = new Date().getFullYear()
const book = ref(null)
const bookRef = ref(null)
const diaryBodyRef = ref(null)
const diaryPageRef = ref(null)
const ready = ref(false)
const tool = ref('turn')
const inkColor = ref('#2B2A33')
const textFonts = DIARY_TEXT_FONTS
const textFontFamily = ref('JingXiaopeng')
const penWidthUi = ref(4)
const brushPresets = BRUSH_PRESETS
const brushId = ref('pen')

const ZOOM_STEPS = [1, 1.25, 1.5, 2]
const ZOOM_STORE_KEY = 'album.diary.viewZoom'
const viewZoom = ref(1)
try {
  const saved = Number(localStorage.getItem(ZOOM_STORE_KEY))
  if (ZOOM_STEPS.includes(saved)) viewZoom.value = saved
} catch { /* ignore */ }
const zoomPercent = computed(() => Math.round(viewZoom.value * 100))

function setViewZoom(z) {
  const next = ZOOM_STEPS.includes(z)
    ? z
    : ZOOM_STEPS.reduce((best, s) => (Math.abs(s - z) < Math.abs(best - z) ? s : best), 1)
  viewZoom.value = next
  try {
    localStorage.setItem(ZOOM_STORE_KEY, String(next))
  } catch { /* ignore */ }
}
function zoomIn() {
  const i = ZOOM_STEPS.indexOf(viewZoom.value)
  setViewZoom(ZOOM_STEPS[Math.min(ZOOM_STEPS.length - 1, (i < 0 ? 0 : i) + 1)])
}
function zoomOut() {
  const i = ZOOM_STEPS.indexOf(viewZoom.value)
  setViewZoom(ZOOM_STEPS[Math.max(0, (i < 0 ? 0 : i) - 1)])
}
function zoomReset() {
  setViewZoom(1)
}
function onDiaryWheel(e) {
  if (!e.ctrlKey && !e.metaKey) return
  e.preventDefault()
  if (e.deltaY < 0) zoomIn()
  else if (e.deltaY > 0) zoomOut()
}
function onDiaryKeyZoom(e) {
  if (!(e.ctrlKey || e.metaKey)) return
  if (e.key === '0') {
    e.preventDefault()
    zoomReset()
  } else if (e.key === '=' || e.key === '+') {
    e.preventDefault()
    zoomIn()
  } else if (e.key === '-') {
    e.preventDefault()
    zoomOut()
  }
}

const textFontCss = computed(() => {
  const hit = textFonts.find((f) => f.id === textFontFamily.value)
  return hit ? hit.css : textFonts[0].css
})
const mediaPickerOpen = ref(false)
const ticketEditorOpen = ref(false)
const ticketEditorData = ref(null)
const ticketEditorStyle = ref(null)
const ticketEditorTarget = ref(null)
const exporting = ref(false)

const tools = [
  { id: 'view', label: '查看', tip: '拿起查看：点击相片/纸条/物品 · 双击翻转背面' },
  { id: 'turn', label: '翻页', tip: '仅翻页：拖页角或按 ← →' },
  { id: 'pen', label: '画笔', tip: '钢笔/铅笔/马克笔/软笔/荧光笔/水彩/炭笔/油画；扁笔与油画会跟笔触方向转' },
  { id: 'text', label: '文字', tip: '仅文字：点击放置文字框' },
  { id: 'media', label: '图片', tip: '仅贴图：拖动缩放；再点本按钮或点空白可导入' },
  { id: 'tape', label: '美纹纸', tip: '拖出胶条：压在胶条下的图/卡片会固定；盖在上面且无胶条的仍可拿起' },
  { id: 'ticket', label: '火车票', tip: '点空白放置；拖动位置；双击拿起查看；点齿轮编辑票面' },
  { id: 'eraser', label: '橡皮', tip: '擦笔迹或点击删除文字/贴图/美纹纸/车票' }
]

const {
  pages: pageContents,
  bindBook,
  setContent,
  ensureRange,
  flushAll
} = useJournalPages()

const sheetPages = computed(() => {
  const n = book.value?.pageCount || 1000
  return Array.from({ length: n }, (_, i) => ({ id: i + 1 }))
})

const penWidth = computed(() => 0.0038 + penWidthUi.value * 0.0024)

function setTool(id) {
  if (tool.value !== id) {
    // 先让文字框失焦写回内容，再切工具
    const active = document.activeElement
    if (active && active.classList?.contains('text-body')) {
      active.blur()
    }
    flushAll()
  }
  // 图片工具：已在该模式再点一次 → 打开导入；首次切入只进入贴图调整
  if (id === 'media' && tool.value === 'media') {
    openMediaPicker()
    return
  }
  tool.value = id
}

function openMediaPicker() {
  mediaPickerOpen.value = true
}

function currentSpread() {
  const exposed = bookRef.value?.spreadPages
  if (exposed && typeof exposed === 'object' && 'value' in exposed) return exposed.value
  return exposed || { left: null, right: null }
}

function mediaSize(item) {
  const aspect = item.aspect && item.aspect > 0 ? item.aspect : 4 / 3
  // 一律按单页坐标存，对开显示时再映射，避免 spread 宽高比拉歪
  const w = mediaWidthForPage(false)
  // 简笔画贴纸不加胶片外框比例
  const h = mediaHeightForWidth(w, aspect, false, { plain: item.kind === 'sketch' })
  return { w, h, aspect }
}

/** 选中文字框时，工具栏颜色同步为该框颜色，便于继续改色 */
function onTextSelect({ color }) {
  if (tool.value !== 'text') return
  if (color && typeof color === 'string') inkColor.value = color
}

function onEditTicket({ layer, pageNo }) {
  if (!layer || layer.type !== 'ticket') return
  ticketEditorTarget.value = {
    id: layer._pageId || layer.id,
    pageNo: pageNo || null,
    side: layer._side || null,
    space: layer.space || 'page'
  }
  ticketEditorData.value = { ...(layer.data || {}) }
  ticketEditorStyle.value = layer.style
    ? JSON.parse(JSON.stringify(layer.style))
    : null
  ticketEditorOpen.value = true
}

function onTicketEditorConfirm(payload) {
  const target = ticketEditorTarget.value
  if (!target?.id) return
  const data = payload?.data || payload
  const style = payload?.style

  const patchLayer = (content) => {
    const layers = [...((content && content.layers) || [])]
    const idx = layers.findIndex((l) => l && l.id === target.id)
    if (idx < 0) return null
    layers[idx] = {
      ...layers[idx],
      data: { ...data },
      style: style ? { ...style } : layers[idx].style
    }
    return { v: 1, layers }
  }

  if (target.space === 'spread' || target.side === 'spread') {
    const left = currentSpread().left
    const host = left || target.pageNo
    if (!host) return
    const next = patchLayer(pageContents.value.get?.(host))
    if (next) setContent(host, next, { markDirty: true })
  } else if (target.pageNo) {
    const next = patchLayer(pageContents.value.get?.(target.pageNo))
    if (next) setContent(target.pageNo, next, { markDirty: true })
  } else {
    const { left, right } = currentSpread()
    for (const n of [left, right].filter(Boolean)) {
      const next = patchLayer(pageContents.value.get?.(n))
      if (next) {
        setContent(n, next, { markDirty: true })
        break
      }
    }
  }

  ticketEditorTarget.value = null
  nextTick(() => bookRef.value?.rebakeVisible?.())
  ElMessage.success('车票已更新')
}

function onMediaConfirm(items) {
  if (!items?.length) return
  const { left, right } = currentSpread()
  if (!left && !right) {
    ElMessage.warning('请先翻开日记页再导入')
    tool.value = 'turn'
    return
  }

  // 贴图挂在单页：交替落到左右页，不跨订口
  const targets = []
  items.forEach((item, i) => {
    const preferLeft = left && (!right || i % 2 === 0)
    const pageNo = preferLeft ? left : right || left
    targets.push({ item, pageNo, i })
  })

  const byPage = new Map()
  for (const t of targets) {
    if (!byPage.has(t.pageNo)) {
      const cur = pageContents.value.get?.(t.pageNo) || { v: 1, layers: [] }
      byPage.set(t.pageNo, [...(cur.layers || [])])
    }
  }

  targets.forEach(({ item, pageNo, i }, idx) => {
    const size = mediaSize(item)
    const col = Math.floor(idx / 2) % 2
    const row = Math.floor(idx / 4)
    const layers = byPage.get(pageNo)
    layers.push({
      id: newId('m'),
      type: 'media',
      space: 'page',
      x: Math.min(0.55, 0.1 + col * 0.45),
      y: Math.min(0.58, 0.14 + row * 0.32),
      w: size.w,
      h: size.h,
      aspect: size.aspect,
      rot: ((i % 5) - 2) * 0.012,
      kind: item.kind || 'image',
      src: item.src || '',
      thumbSrc: item.thumbSrc || item.src || '',
      photoId: item.photoId ?? null,
      fileName: item.fileName || ''
    })
  })

  for (const [pageNo, layers] of byPage) {
    setContent(pageNo, { v: 1, layers }, { markDirty: true })
  }

  // 先预热缩略图，再拉清晰大图；大图就绪后触发纸面 rebake
  const onHiRes = () => bookRef.value?.rebakeVisible?.()
  items.forEach((item) => {
    if (item.thumbSrc) ensureMediaImage(item.thumbSrc)
    if (item.src) ensureMediaImage(item.src, onHiRes)
  })

  tool.value = 'media'
  ElMessage.success(`已导入 ${items.length} 项，可拖动调整位置`)
}

function goBack() {
  flushAll().finally(() => {
    proxy.$tab.navigatePage({ path: '/photos/index' })
  })
}

async function onExport(format) {
  if (exporting.value) return
  exporting.value = true
  const loading = ElLoading.service({
    lock: true,
    text: '正在准备导出…',
    background: 'rgba(40, 32, 22, 0.28)'
  })
  try {
    await flushAll()
    const pageCount = book.value?.pageCount || 1000
    // 拉齐已存页，避免只导出当前缓存
    await ensureRange(1, pageCount)
    const pagesMap = pageContents.value
    const title = book.value?.title || '相册日记'
    const onProgress = ({ current, total, pageNo }) => {
      loading.setText(`正在导出第 ${pageNo} 页（${current}/${total}）…`)
    }
    // 按需加载 jspdf/docx，避免拖垮日记首屏
    const { exportDiaryDocx, exportDiaryPdf } = await import('./exportDiary.js')
    const result =
      format === 'docx'
        ? await exportDiaryDocx({ pagesMap, title, onProgress })
        : await exportDiaryPdf({ pagesMap, title, onProgress })
    ElMessage.success(`已导出 ${result.count} 页：${result.name}`)
  } catch (e) {
    console.warn('[diary] export failed', e)
    ElMessage.error(e?.message || '导出失败，请稍后重试')
  } finally {
    loading.close()
    exporting.value = false
  }
}

function onBookChange() {
  flushAll()
}

function onNeedPages({ from, to }) {
  ensureRange(from, to)
}

function onUpdateContent({ pageNo, content }) {
  setContent(pageNo, content, { markDirty: true })
}

const DIARY_MAIN_BG = '#ebe6dc'
let savedMainBg = null
let paintedMain = false

function paintMainDiaryBg() {
  const el = document.querySelector('.app-main')
  if (!el || paintedMain) return
  // keep-alive 下离开页不会 unmount；必须在 deactivated 还原，否则其它页一直是日记米色
  savedMainBg = el.style.background
  el.style.background = DIARY_MAIN_BG
  paintedMain = true
}

function restoreMainBg() {
  const el = document.querySelector('.app-main')
  if (!el || !paintedMain) return
  if (savedMainBg) el.style.background = savedMainBg
  else el.style.removeProperty('background')
  savedMainBg = null
  paintedMain = false
}

async function bootstrap() {
  try {
    const res = await getMineBook()
    book.value = res.data
    bindBook(book.value.bookId)
    ready.value = true
  } catch (e) {
    ElMessage.error('无法打开日记本，请确认已登录且后端已执行 journal_init.sql')
    ready.value = false
  }
}

watch(tool, (v, old) => {
  if (old && old !== v) flushAll()
})

onMounted(() => {
  paintMainDiaryBg()
  ensureDiaryFonts().then((ok) => {
    if (ok) bookRef.value?.rebakeVisible?.()
    // 失败只打控制台，避免一进页就弹「请硬刷新」（多为 check 误判或路径暂不可用）
  })
  bootstrap()
  window.addEventListener('keydown', onDiaryKeyZoom)
  // 绑在整页，避免只在 body 空白处才能 Ctrl+滚轮
  const zoomEl = diaryPageRef.value || diaryBodyRef.value
  zoomEl?.addEventListener('wheel', onDiaryWheel, { passive: false })
  onDiaryWheel._el = zoomEl
})

onActivated(() => {
  paintMainDiaryBg()
})

onDeactivated(() => {
  restoreMainBg()
})

onUnmounted(() => {
  flushAll()
  restoreMainBg()
  window.removeEventListener('keydown', onDiaryKeyZoom)
  onDiaryWheel._el?.removeEventListener('wheel', onDiaryWheel)
  onDiaryWheel._el = null
})
</script>

<style scoped lang="scss">
.diary-page {
  display: flex;
  flex-direction: column;
  margin: -20px;
  width: calc(100% + 40px);
  height: calc(100vh - 84px + 40px);
  min-height: 560px;
  background: #ebe6dc;
  overflow: hidden;
}

.diary-header {
  flex: none;
  display: flex;
  align-items: center;
  gap: 12px;
  padding: 22px 16px 4px;
  z-index: 2;
}

.back-btn {
  width: 34px;
  height: 34px;
  border: 0;
  border-radius: 10px;
  background: rgba(255, 252, 245, 0.65);
  color: #3e3426;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  flex: none;
  &:hover {
    background: rgba(255, 252, 245, 0.95);
  }
}

.tool-bar {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-wrap: wrap;
  padding: 4px;
  border-radius: 12px;
  background: rgba(255, 252, 245, 0.55);
  border: 1px solid rgba(62, 52, 38, 0.08);
}

.tool-btn {
  border: 0;
  border-radius: 8px;
  padding: 6px 12px;
  background: transparent;
  color: rgba(62, 52, 38, 0.72);
  font-size: 13px;
  letter-spacing: 0.04em;
  font-family: 'Zen Kaku Gothic New', 'Noto Sans SC', sans-serif;
  cursor: pointer;
  &:hover {
    background: rgba(255, 252, 245, 0.9);
  }
  &.active {
    background: rgba(43, 42, 51, 0.9);
    color: #f7f2e8;
  }
}

.tool-sep {
  width: 1px;
  height: 18px;
  margin: 0 4px;
  background: rgba(62, 52, 38, 0.14);
}

.zoom-wrap {
  display: inline-flex;
  align-items: center;
  gap: 2px;
}

.zoom-btn {
  min-width: 28px;
  padding: 6px 8px;
  font-size: 16px;
  line-height: 1;
  &:disabled {
    opacity: 0.35;
    cursor: default;
  }
}

.zoom-label {
  min-width: 48px;
  padding: 6px 6px;
  font-variant-numeric: tabular-nums;
  font-size: 12px;
}

.color-wrap {
  width: 28px;
  height: 28px;
  border-radius: 8px;
  overflow: hidden;
  border: 1px solid rgba(62, 52, 38, 0.16);
  display: inline-flex;
  cursor: pointer;
  &.disabled {
    opacity: 0.35;
    cursor: default;
    pointer-events: none;
  }
}

.color-input {
  width: 40px;
  height: 40px;
  border: 0;
  padding: 0;
  transform: translate(-6px, -6px);
  cursor: pointer;
  background: transparent;
  &:disabled {
    cursor: default;
  }
}

.font-wrap {
  display: inline-flex;
  align-items: center;
  &.disabled {
    opacity: 0.35;
    pointer-events: none;
  }
}

.font-select {
  height: 28px;
  max-width: 108px;
  padding: 0 8px;
  border-radius: 8px;
  border: 1px solid rgba(62, 52, 38, 0.16);
  background: rgba(255, 252, 245, 0.9);
  color: #3e3426;
  font-size: 12px;
  font-family: inherit;
  cursor: pointer;
  outline: none;
  &:disabled {
    cursor: default;
  }
}

.brush-wrap {
  display: inline-flex;
  align-items: center;
  &.disabled {
    opacity: 0.35;
    pointer-events: none;
  }
}

.brush-select {
  height: 28px;
  max-width: 88px;
  padding: 0 8px;
  border-radius: 8px;
  border: 1px solid rgba(62, 52, 38, 0.16);
  background: rgba(255, 252, 245, 0.9);
  color: #3e3426;
  font-size: 12px;
  font-family: inherit;
  cursor: pointer;
  outline: none;
  &:disabled {
    cursor: default;
  }
}

.width-wrap {
  display: inline-flex;
  align-items: center;
  padding: 0 6px;
  &.disabled {
    opacity: 0.35;
    pointer-events: none;
  }
}

.width-input {
  width: 72px;
  accent-color: #2b2a33;
}

.export-btn {
  &:disabled {
    opacity: 0.55;
    cursor: default;
  }
}

.diary-body {
  flex: 1;
  min-height: 0;
  position: relative;
}

.diary-loading {
  position: absolute;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  color: rgba(62, 52, 38, 0.5);
  font-family: 'Jost', 'Zen Kaku Gothic New', sans-serif;
  letter-spacing: 0.08em;
}

@media (max-width: 768px) {
  .diary-page {
    margin: -15px;
    width: calc(100% + 30px);
    height: calc(100vh - 50px + 30px);
  }

  .diary-header {
    padding: 18px 14px 4px;
  }
}
</style>

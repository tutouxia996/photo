<template>
  <div class="cmbok-shelf">
    <header class="shelf-top">
      <div class="shelf-top-row">
        <h1 class="shelf-title">仿真书架</h1>
        <div class="mode-switch" role="tablist">
          <button
            type="button"
            class="mode-item"
            :class="{ on: mode === 'showcase' }"
            title="展陈模式"
            @click="setMode('showcase')"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path
                fill="currentColor"
                d="M4 5h9v14H4V5zm11 0h5v6h-5V5zm0 8h5v6h-5v-6z"
              />
            </svg>
          </button>
          <button
            type="button"
            class="mode-item"
            :class="{ on: mode === 'upright' }"
            title="纯净竖立"
            @click="setMode('upright')"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="5" y="3" width="3" height="18" rx="0.6" fill="currentColor" />
              <rect x="10.5" y="3" width="3" height="18" rx="0.6" fill="currentColor" />
              <rect x="16" y="3" width="3" height="18" rx="0.6" fill="currentColor" />
            </svg>
          </button>
        </div>
        <div class="shelf-actions">
          <button
            type="button"
            class="import-btn"
            :disabled="importing"
            title="从本地文件导入 epub/pdf/txt 等图书"
            @click="triggerImport"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path
                fill="currentColor"
                d="M12 3l4 4h-3v6h-2V7H8l4-4zm-7 14h14v2H5v-2z"
              />
            </svg>
            <span>{{ importing ? `导入中 ${importProgress}` : '导入本地图书' }}</span>
          </button>
          <input
            ref="fileInputRef"
            class="file-input"
            type="file"
            multiple
            :accept="IMPORT_ACCEPT"
            @change="onFilesPicked"
          />
        </div>
      </div>
      <p class="shelf-desc">
        {{
          mode === 'showcase'
            ? '全部封面朝外正面展示，自适应精装网格架'
            : '全部垂直立放书脊，空间利用率高'
        }}
        <template v-if="userBooks.length">
          · 已导入 {{ userBooks.length }} 本本地书
        </template>
      </p>
    </header>

    <div v-if="!books.length" class="shelf-empty">
      <p>书架还是空的</p>
      <p class="shelf-empty-hint">点击右上角「导入本地图书」添加 epub / pdf / txt</p>
    </div>

    <!-- 纯净竖立：立体书块；悬停出图标，点击图标再选摆放样式 -->
    <div v-else-if="mode === 'upright'" class="shelf-scene upright">
      <div class="shelf-row" @mouseleave="onRowLeave">
        <div
          v-for="(book, bookIdx) in books"
          :key="book.id"
          class="book"
          :class="bookStateClass(book)"
          :style="bookCssVars(book, bookIdx)"
          @mouseenter="activateBook(book.id)"
        >
          <!-- 书本体运动层（可 3D 抽出）；交互控件不放这里，避免点不到 -->
          <div class="book-motion">
            <div class="book-cube">
              <!-- 展陈：封面朝外 -->
              <template v-if="bookStance(book) === 'showcase'">
                <div class="face cover-front-idle">
                  <img :src="coverUrl(book)" :alt="book.shortTitle" draggable="false" />
                </div>
                <div class="face cover-spine-mini" />
              </template>
              <!-- 平躺：书脊横放朝外（竖书脊旋转，不是封面裁切） -->
              <template v-else-if="bookStance(book) === 'flat'">
                <div class="flat-slab">
                  <div class="flat-spine-rot">
                    <img
                      :src="spineUrl(book)"
                      :alt="book.shortTitle"
                      draggable="false"
                    />
                  </div>
                  <span class="flat-page-edge" />
                  <span class="flat-spine-gloss" />
                </div>
              </template>
              <!-- 竖立 / 左倾 / 右倾 -->
              <template v-else>
                <div class="face spine-face">
                  <img :src="spineUrl(book)" :alt="book.shortTitle" draggable="false" />
                  <span class="spine-gloss" />
                </div>
                <div
                  v-if="
                    activeId === book.id &&
                    (bookStance(book) === 'upright' ||
                      bookStance(book) === 'leanLeft' ||
                      bookStance(book) === 'leanRight')
                  "
                  class="face cover-face"
                >
                  <img :src="coverUrl(book)" alt="" draggable="false" />
                </div>
              </template>
            </div>
          </div>

          <!-- 交互层：只跟倾斜角走（2D），不进 3D 抽出，保证可点 -->
          <div class="book-chrome" @mouseenter="activateBook(book.id)">
            <button
              v-show="activeId === book.id"
              type="button"
              class="stance-pin"
              title="摆放样式"
              @click.stop="onPinDown(book.id)"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path
                  fill="currentColor"
                  d="M12 6V3L8 7l4 4V8c2.76 0 5 2.24 5 5a5 5 0 0 1-8.66 3.44l-1.42 1.42A7 7 0 0 0 19 13c0-3.87-3.13-7-7-7zm-5 2.56L5.14 7.14A7 7 0 0 0 5 13c0 3.87 3.13 7 7 7v3l4-4-4-4v3a5 5 0 0 1-5-5c0-.9.24-1.75.66-2.48z"
                />
              </svg>
            </button>

            <div
              v-show="menuId === book.id"
              class="stance-pop"
              @mousedown.stop
              @click.stop
            >
              <div class="stance-pop-inner">
                <button
                  v-for="opt in STANCE_OPTIONS"
                  :key="opt.id"
                  type="button"
                  class="stance-opt"
                  :class="{ on: bookStance(book) === opt.id }"
                  @click.stop.prevent="setBookStance(book, opt.id)"
                >
                  {{ opt.label }}
                </button>
              </div>
              <span class="stance-caret" />
            </div>
          </div>
          <div class="book-shade" />
        </div>
      </div>
      <div class="shelf-board" aria-hidden="true" />
    </div>

    <!-- 展陈模式：封面朝外立在架上 -->
    <div v-else class="shelf-scene showcase">
      <div
        v-for="(row, ri) in showcaseRows"
        :key="'r' + ri"
        class="showcase-block"
      >
        <div class="shelf-row-3d showcase-row" @mouseleave="onRowLeave">
          <div
            v-for="book in row"
            :key="book.id"
            class="cover-3d"
            :class="{ pulled: activeId === book.id }"
            :style="coverCssVars(book)"
            @mouseenter="activateBook(book.id)"
          >
            <div class="cover-rig">
              <div class="face cover-front">
                <img :src="coverUrl(book)" :alt="book.shortTitle" draggable="false" />
              </div>
              <div class="face cover-spine-side" />
              <div class="face cover-pages" />
            </div>
            <div class="book-ground-shadow wide" />
          </div>
        </div>
        <div class="shelf-ledge">
          <div class="ledge-line" />
          <div class="ledge-shade" />
        </div>
      </div>
    </div>
  </div>
</template>

<script setup>
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { ElMessage } from 'element-plus'
import {
  IMPORT_ACCEPT,
  isImportableFile,
  parseFileName,
  processLocalFile,
  regenerateSpineForBook
} from './importBook'
import {
  clearAllLocalBooks,
  findLocalByTitleExt,
  listLocalBooks,
  putLocalBook
} from './localStore'

const coverModules = import.meta.glob('@/assets/bookshelf/covers/*.png', {
  eager: true,
  import: 'default'
})
const spineModules = import.meta.glob('@/assets/bookshelf/spines/*.png', {
  eager: true,
  import: 'default'
})

function mapAssets(modules) {
  return Object.fromEntries(
    Object.entries(modules).map(([path, url]) => [path.split('/').pop(), url])
  )
}

const covers = mapAssets(coverModules)
const spines = mapAssets(spineModules)

const STANCE_OPTIONS = [
  { id: 'upright', label: '竖立' },
  { id: 'flat', label: '平躺' },
  { id: 'leanLeft', label: '左倾' },
  { id: 'leanRight', label: '右倾' },
  { id: 'showcase', label: '展陈' }
]
const STANCE_IDS = STANCE_OPTIONS.map((o) => o.id)
const STANCE_STORAGE_KEY = 'sim-shelf-stances'
const DATA_WIPE_KEY = 'sim-shelf-data-wiped-20260330'

/* 侧倾：够明显，又不过分拉大邻书底缝 */
const LEAN_DEG = 8

const userBooks = ref([])
const mode = ref(localStorage.getItem('sim-shelf-mode') || 'upright')
const activeId = ref(null)
const menuId = ref(null)
const importing = ref(false)
const importProgress = ref('')
const fileInputRef = ref(null)
const stanceMap = ref(loadStanceMap())
let leaveTimer = 0

const books = computed(() => userBooks.value)

function loadStanceMap() {
  try {
    const raw = JSON.parse(localStorage.getItem(STANCE_STORAGE_KEY) || '{}')
    return raw && typeof raw === 'object' ? raw : {}
  } catch {
    return {}
  }
}

function persistStanceMap() {
  localStorage.setItem(STANCE_STORAGE_KEY, JSON.stringify(stanceMap.value))
}

function bookStance(book) {
  return stanceMap.value[book.id] || book.stance || 'upright'
}

function activateBook(id) {
  if (leaveTimer) {
    clearTimeout(leaveTimer)
    leaveTimer = 0
  }
  if (activeId.value !== id) menuId.value = null
  activeId.value = id
}

function toggleStanceMenu(id) {
  if (leaveTimer) {
    clearTimeout(leaveTimer)
    leaveTimer = 0
  }
  menuId.value = menuId.value === id ? null : id
  activeId.value = id
}

let lastPinAt = 0
function onPinDown(id) {
  // 同一次按下可能同时冒泡 pointerdown + click；短窗去重
  const now = Date.now()
  if (now - lastPinAt < 360) return
  lastPinAt = now
  if (leaveTimer) {
    clearTimeout(leaveTimer)
    leaveTimer = 0
  }
  activeId.value = id
  // 再次点同一图标才关闭；避免连击被当成“点了没开”
  menuId.value = menuId.value === id ? null : id
}

function bookStateClass(book) {
  const stance = bookStance(book)
  const hovering = activeId.value === book.id && !menuId.value
  return {
    // 竖立/左倾/右倾悬停时统一抽出；平躺与展陈用各自的轻抬
    pulled: hovering && (stance === 'upright' || stance === 'leanLeft' || stance === 'leanRight'),
    dim: activeId.value && activeId.value !== book.id,
    [`stance-${stance}`]: true,
    active: activeId.value === book.id,
    'menu-open': menuId.value === book.id
  }
}

async function setBookStance(book, stance) {
  if (!STANCE_IDS.includes(stance)) return
  activateBook(book.id)
  stanceMap.value = { ...stanceMap.value, [book.id]: stance }
  persistStanceMap()
  menuId.value = null
  // 本地导入书同步写入 IndexedDB
  const idx = userBooks.value.findIndex((b) => b.id === book.id)
  if (idx >= 0) {
    const next = { ...userBooks.value[idx], stance }
    userBooks.value.splice(idx, 1, next)
    try {
      await putLocalBook(next)
    } catch (e) {
      console.warn('save stance failed', e)
    }
  }
}

function onRowLeave() {
  if (leaveTimer) clearTimeout(leaveTimer)
  leaveTimer = window.setTimeout(() => {
    activeId.value = null
    menuId.value = null
    leaveTimer = 0
  }, 160)
}

onMounted(async () => {
  // 避免布局 overflow:hidden 裁切书上方摆放气泡
  document.querySelector('.app-main')?.classList.add('shelf-overflow')
  try {
    // 一次性清空历史书籍与摆放缓存（资源目录已清空）
    if (!localStorage.getItem(DATA_WIPE_KEY)) {
      await clearAllLocalBooks()
      localStorage.removeItem(STANCE_STORAGE_KEY)
      stanceMap.value = {}
      localStorage.setItem(DATA_WIPE_KEY, '1')
      userBooks.value = []
      return
    }

    const list = await listLocalBooks()
    // 旧导入书脊是整段旋转侧躺字，升级为正立竖排
    const fixed = []
    for (const book of list) {
      // 合并已存摆放样式
      if (book.stance && !stanceMap.value[book.id]) {
        stanceMap.value[book.id] = book.stance
      }
      if (book.spineVersion >= 9) {
        fixed.push(book)
        continue
      }
      try {
        const next = await regenerateSpineForBook(book)
        if (book.stance) next.stance = book.stance
        await putLocalBook(next)
        fixed.push(next)
      } catch (e) {
        console.warn('regen spine failed', book.id, e)
        fixed.push(book)
      }
    }
    persistStanceMap()
    userBooks.value = fixed
  } catch (e) {
    console.warn('load local books failed', e)
  }
})

onUnmounted(() => {
  if (leaveTimer) clearTimeout(leaveTimer)
  document.querySelector('.app-main')?.classList.remove('shelf-overflow')
})

function setMode(next) {
  mode.value = next
  localStorage.setItem('sim-shelf-mode', next)
  activeId.value = null
  menuId.value = null
}

function coverUrl(book) {
  if (book.coverUrl) return book.coverUrl
  return covers[book.cover] || ''
}

function spineUrl(book) {
  if (book.spineUrl) return book.spineUrl
  const url = spines[book.spineImage] || coverUrl(book)
  if (!url || typeof url !== 'string') return url
  // 强制刷新演示书脊贴图缓存
  return url.includes('?') ? `${url}&v=spine9` : `${url}?v=spine9`
}

/** 书顶水平偏移（rotateZ）≈ h·sinθ */
function leanTipX(book) {
  return Math.ceil(book.spineHeight * Math.sin((LEAN_DEG * Math.PI) / 180))
}

/**
 * 与下一本间距：
 * - 同向 / 相背：贴紧
 * - 相向 / 顶进：按 tip 让位（0.9 倍，顶部轻靠、底缝不至于过大）
 */
function leanGapAfter(book, index) {
  const next = books.value[index + 1]
  if (!next) return 1
  const a = bookStance(book)
  const b = bookStance(next)
  const tipA = leanTipX(book)
  const tipB = leanTipX(next)

  if (a === 'leanRight' && b === 'leanRight') return 0
  if (a === 'leanLeft' && b === 'leanLeft') return 0
  if (a === 'leanLeft' && b === 'leanRight') return 0
  if (a === 'leanRight' && b === 'leanLeft') return Math.max(4, Math.round((tipA + tipB) * 0.9))
  if (a === 'leanRight') return Math.max(3, Math.round(tipA * 0.9))
  if (b === 'leanLeft') return Math.max(3, Math.round(tipB * 0.9))
  return 1
}

function bookCssVars(book, index = 0) {
  // 书块进深 ≈ 封面可见宽度；抽出侧倾时露出侧面
  const depth = Math.max(48, Math.round(book.spineHeight * 0.48))
  const stance = bookStance(book)
  const coverW = Math.max(56, Math.round(book.spineHeight * 0.46))
  // 平躺：书脊横放——宽=书高、高=书脊厚
  const flatW = book.spineHeight
  const flatH = Math.max(12, book.spineWidth)
  const leanGap = leanGapAfter(book, index)
  const leanRad = (LEAN_DEG * Math.PI) / 180
  // 远底角下沉量：抬起后最低点贴齐搁板，不穿出书架
  const leanLift = Math.ceil(book.spineWidth * Math.sin(leanRad))
  return {
    '--bw': book.spineWidth + 'px',
    '--bh': book.spineHeight + 'px',
    '--bd': depth + 'px',
    '--cw': coverW + 'px',
    '--flat-w': flatW + 'px',
    '--flat-h': flatH + 'px',
    '--lean-gap': leanGap + 'px',
    '--lean-lift': leanLift + 'px',
    '--lean': stance === 'leanLeft' ? `-${LEAN_DEG}deg` : stance === 'leanRight' ? `${LEAN_DEG}deg` : '0deg'
  }
}

function coverCssVars(book) {
  const w = 86 + (book.spineWidth % 20)
  return {
    '--cw': w + 'px',
    '--ch': Math.round(w * 1.42) + 'px',
    '--sw': Math.max(10, Math.round(book.spineWidth * 0.55)) + 'px'
  }
}

const showcaseRows = computed(() => {
  const n = 6
  const rows = []
  const list = books.value
  for (let i = 0; i < list.length; i += n) rows.push(list.slice(i, i + n))
  return rows
})

function triggerImport() {
  if (importing.value) return
  fileInputRef.value?.click()
}

async function onFilesPicked(e) {
  const files = [...(e.target.files || [])]
  e.target.value = ''
  if (!files.length) return

  importing.value = true
  let imported = 0
  let skipped = 0
  let failed = 0
  const seen = new Set()

  try {
    for (let i = 0; i < files.length; i++) {
      const file = files[i]
      importProgress.value = `${i + 1}/${files.length}`
      if (!isImportableFile(file)) {
        failed++
        continue
      }
      const { title, ext } = parseFileName(file)
      const key = `${title.toLowerCase()}:${ext}`
      if (seen.has(key)) {
        skipped++
        continue
      }
      seen.add(key)
      try {
        const dup = await findLocalByTitleExt(title, ext)
        if (dup) {
          skipped++
          continue
        }
        const book = await processLocalFile(file)
        await putLocalBook(book)
        userBooks.value = [book, ...userBooks.value]
        imported++
      } catch (err) {
        console.warn('import failed', file.name, err)
        failed++
      }
    }
  } finally {
    importing.value = false
    importProgress.value = ''
  }

  const parts = []
  if (imported) {
    parts.push(imported === 1 ? '已导入 1 本' : `已导入 ${imported} 本`)
  }
  if (skipped) parts.push(`${skipped} 本已在书架`)
  if (failed) parts.push(`${failed} 本导入失败`)
  if (!parts.length) parts.push('导入失败')
  ElMessage({
    type: imported ? 'success' : failed && !skipped ? 'error' : 'warning',
    message: parts.join('，'),
    duration: 2500
  })
}
</script>

<style scoped lang="scss">
.cmbok-shelf {
  --ink: #1c1c1e;
  --muted: #8e8e93;
  --bg0: #f7f7f8;
  --bg1: #ffffff;
  min-height: calc(100vh - 84px);
  margin: -20px;
  padding: 28px 36px 80px;
  /* 贴近 Cmbok 书架主区：近白、少花纹 */
  background: #f6f6f7;
  color: var(--ink);
  font-family: "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
  /* 只用 clip 横向，避免 overflow-x:hidden 把 overflow-y 算成 auto 裁切气泡 */
  overflow-x: clip;
  overflow-y: visible;
}

.shelf-top {
  margin-bottom: 28px;
}

.shelf-top-row {
  display: flex;
  align-items: center;
  gap: 14px;
  flex-wrap: wrap;
}

.shelf-actions {
  margin-left: auto;
  display: flex;
  align-items: center;
  gap: 8px;
}

.import-btn {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 34px;
  padding: 0 14px;
  border: 0;
  border-radius: 999px;
  background: #111;
  color: #fff;
  font-size: 13px;
  font-weight: 600;
  cursor: pointer;
  box-shadow: 0 8px 20px rgba(0, 0, 0, 0.12);
  transition: opacity 0.2s ease, transform 0.2s ease;

  svg {
    width: 14px;
    height: 14px;
  }

  &:hover:not(:disabled) {
    transform: translateY(-1px);
  }

  &:disabled {
    opacity: 0.55;
    cursor: wait;
  }
}

.file-input {
  display: none;
}

.shelf-title {
  margin: 0;
  font-size: 28px;
  font-weight: 700;
  letter-spacing: 0.02em;
  line-height: 1;
}

.mode-switch {
  display: inline-flex;
  padding: 3px;
  border-radius: 999px;
  background: rgba(255, 255, 255, 0.95);
  box-shadow:
    0 1px 2px rgba(0, 0, 0, 0.05),
    0 10px 24px rgba(0, 0, 0, 0.06);
}

.mode-item {
  width: 34px;
  height: 34px;
  border: 0;
  border-radius: 50%;
  background: transparent;
  color: #6b6b70;
  display: grid;
  place-items: center;
  cursor: pointer;
  transition: background 0.2s ease, color 0.2s ease;

  svg {
    width: 15px;
    height: 15px;
  }

  &.on {
    background: #e7e7ea;
    color: #111;
  }
}

.shelf-desc {
  margin: 10px 0 0;
  font-size: 13px;
  color: var(--muted);
}

.shelf-empty {
  margin-top: 48px;
  padding: 56px 24px;
  text-align: center;
  color: var(--muted);
  border: 1px dashed rgba(60, 60, 70, 0.18);
  border-radius: 8px;
  background: rgba(255, 255, 255, 0.55);

  p {
    margin: 0;
    font-size: 15px;
    color: #3a3a3e;
  }

  .shelf-empty-hint {
    margin-top: 8px;
    font-size: 13px;
    color: var(--muted);
  }
}

.shelf-scene {
  position: relative;
}

.shelf-row,
.shelf-row-3d {
  position: relative;
  z-index: 2;
  display: flex;
  align-items: flex-end;
  justify-content: flex-start;
  gap: 0;
  min-height: 300px;
  /* 底边贴齐搁板：勿留 padding 再负 margin 上叠，否则平躺浮空、倾斜切脚 */
  padding: 96px 16px 0;
  /* 不要在行上设 perspective，否则子项按 3D 深度排序，z-index 失效 */
  overflow: visible;
}

/* ========== 纯净竖立：Cmbok 立体书块 SimulationPullOut ========== */
.book {
  position: relative;
  width: var(--bw);
  height: var(--bh);
  flex: 0 0 auto;
  cursor: pointer;
  z-index: 2;
  margin-right: var(--lean-gap, 2px);
  /* 静置关闭透视，杜绝 idle 右侧 3D 抗锯齿奶油竖条；抽出再开 */
  perspective: none;
  perspective-origin: 50% 80%;
  transform-style: flat;
  overflow: visible;
  transition:
    opacity 0.22s ease,
    width 0.28s ease,
    height 0.28s ease,
    margin 0.28s ease;

  /* 静置层级：展陈略高、平躺略低；交互时必须再抬，否则倾斜规则会盖掉 */
  &.stance-flat {
    width: var(--flat-w);
    height: var(--flat-h);
    margin-left: 4px;
    margin-right: calc(4px + var(--lean-gap, 0px));
    z-index: 1;
    perspective: none;
  }

  &.stance-showcase {
    width: var(--cw);
    margin-left: 4px;
    margin-right: calc(4px + var(--lean-gap, 0px));
    z-index: 3;
  }

  /* 倾斜：槽宽=书脊宽；切勿写 margin:0，否则会清掉 --lean-gap */
  &.stance-leanLeft,
  &.stance-leanRight {
    width: var(--bw);
    margin-left: 0;
    margin-right: var(--lean-gap, 2px);
  }

  /* 交互置顶：写在 stance 之后，保证倾斜/平躺悬停不被邻书挡住 */
  &.pulled,
  &.active,
  &.menu-open {
    z-index: 80;
    perspective: 900px;
  }

  &.dim {
    opacity: 0.92;
  }

  &::after {
    content: '';
    position: absolute;
    inset: -36px -12px -8px -12px;
    /* 热区不抢点击，否则会挡住书脊上方图标 */
    pointer-events: none;
  }

  &.active::after,
  &.menu-open::after {
    /* 盖住图标到菜单之间的空隙，避免移入菜单时丢失悬停 */
    inset: -100px -28px -8px -28px;
  }
}

.book-motion {
  position: absolute;
  left: 0;
  bottom: 0;
  width: var(--bw);
  height: var(--bh);
  transform-style: flat;
  transform-origin: 50% 100%;
  transform: translate3d(0, 0, 0) rotateY(0deg) rotateX(0deg) rotateZ(0deg);
  transition: transform 0.32s cubic-bezier(0.18, 0.88, 0.22, 1);
  will-change: transform;
  pointer-events: none;
}

.book.pulled .book-motion,
.book.active.stance-showcase .book-motion {
  transform-style: preserve-3d;
}

/* 倾斜：rotateZ 保持矩形；按远底角下沉量抬起，最低点贴搁板、不穿出书架 */
.book.stance-leanLeft .book-motion {
  left: 0;
  bottom: 0;
  transform: translateY(calc(-1 * var(--lean-lift))) rotateZ(var(--lean));
  transform-origin: 100% 100%;
}

.book.stance-leanRight .book-motion {
  left: 0;
  bottom: 0;
  transform: translateY(calc(-1 * var(--lean-lift))) rotateZ(var(--lean));
  transform-origin: 0 100%;
}

.book.stance-flat .book-motion {
  width: var(--flat-w);
  height: var(--flat-h);
  transform: none;
  transform-style: flat;
}

.book.stance-showcase .book-motion {
  width: var(--cw);
  height: var(--bh);
  transform: none;
}

/* 竖立抽出：上浮 + 前伸 + 侧转露封面 */
.book.pulled.stance-upright .book-motion,
.book.pulled:not(.stance-leanLeft):not(.stance-leanRight):not(.stance-flat):not(.stance-showcase)
  .book-motion {
  transform: translate3d(0, -14px, 40px) rotateY(-22deg) rotateX(-4deg);
}

/* 左/右倾抽出：在 lean-lift 之上再上浮，侧转露侧面 */
.book.pulled.stance-leanLeft .book-motion {
  transform: translate3d(0, calc(-14px - var(--lean-lift)), 36px) rotateZ(var(--lean))
    rotateY(-20deg) rotateX(-3deg);
  transform-origin: 100% 100%;
}

.book.pulled.stance-leanRight .book-motion {
  transform: translate3d(0, calc(-14px - var(--lean-lift)), 36px) rotateZ(var(--lean))
    rotateY(-20deg) rotateX(-3deg);
  transform-origin: 0 100%;
}

.book.active.stance-flat .book-motion {
  transform: translate3d(0, -8px, 0);
}

.book.active.stance-showcase .book-motion {
  transform: translate3d(0, -12px, 22px) rotateY(-10deg);
}

.book-cube {
  position: absolute;
  inset: 0;
  transform-style: preserve-3d;
  pointer-events: none;
  background: transparent;
}

/* ===== 交互层：图标/菜单（2D，跟随倾斜，不进 3D） ===== */
.book-chrome {
  position: absolute;
  left: 0;
  bottom: 0;
  width: var(--bw);
  height: var(--bh);
  z-index: 120;
  pointer-events: none;
  transform-origin: 50% 100%;
  transition: transform 0.32s cubic-bezier(0.18, 0.88, 0.22, 1);
}

.book.stance-leanLeft .book-chrome {
  left: 0;
  bottom: 0;
  transform: translateY(calc(-1 * var(--lean-lift))) rotateZ(var(--lean));
  transform-origin: 100% 100%;
}

.book.stance-leanRight .book-chrome {
  left: 0;
  bottom: 0;
  transform: translateY(calc(-1 * var(--lean-lift))) rotateZ(var(--lean));
  transform-origin: 0 100%;
}

.book.stance-flat .book-chrome {
  width: var(--flat-w);
  height: var(--flat-h);
  transform: none;
}

.book.stance-showcase .book-chrome {
  width: var(--cw);
  height: var(--bh);
  transform: none;
}

.book.active.stance-leanLeft .book-chrome {
  transform: translate3d(0, calc(-14px - var(--lean-lift)), 0) rotateZ(var(--lean));
}

.book.active.stance-leanRight .book-chrome {
  transform: translate3d(0, calc(-14px - var(--lean-lift)), 0) rotateZ(var(--lean));
}

.book.active.stance-upright .book-chrome,
.book.active:not(.stance-leanLeft):not(.stance-leanRight):not(.stance-flat):not(.stance-showcase)
  .book-chrome {
  transform: translate3d(0, -10px, 0);
}

.book.active.stance-flat .book-chrome {
  transform: translate3d(0, -10px, 0);
}

.book.active.stance-showcase .book-chrome {
  transform: translate3d(0, -10px, 0);
}

/* ===== 书脊上方锚点图标 ===== */
.stance-pin {
  position: absolute;
  left: 50%;
  top: -36px;
  transform: translateX(-50%);
  width: 32px;
  height: 32px;
  border: 0;
  border-radius: 50%;
  background: rgba(40, 40, 44, 0.94);
  color: #fff;
  display: grid;
  place-items: center;
  cursor: pointer;
  pointer-events: auto;
  z-index: 130;
  box-shadow: 0 2px 10px rgba(0, 0, 0, 0.28);
  -webkit-tap-highlight-color: transparent;
  touch-action: manipulation;

  /* 扩大可点热区，避免点偏 */
  &::before {
    content: '';
    position: absolute;
    inset: -12px;
  }

  svg {
    width: 14px;
    height: 14px;
    pointer-events: none;
  }

  &:hover,
  .book.menu-open & {
    background: rgba(20, 20, 24, 0.96);
  }
}

/* ===== 点击图标后的摆放菜单 ===== */
.stance-pop {
  position: absolute;
  left: 50%;
  bottom: calc(100% + 34px);
  transform: translateX(-50%);
  z-index: 140;
  pointer-events: auto;
  animation: stance-in 0.16s ease both;
}

.stance-pop-inner {
  display: flex;
  align-items: center;
  gap: 0;
  padding: 4px;
  border-radius: 999px;
  background: rgba(45, 45, 48, 0.94);
  box-shadow:
    0 8px 24px rgba(0, 0, 0, 0.22),
    0 1px 0 rgba(255, 255, 255, 0.08) inset;
  backdrop-filter: blur(8px);
  white-space: nowrap;
}

.stance-opt {
  appearance: none;
  border: 0;
  background: transparent;
  color: rgba(255, 255, 255, 0.88);
  font-size: 12px;
  font-weight: 600;
  line-height: 1;
  padding: 8px 11px;
  border-radius: 999px;
  cursor: pointer;
  position: relative;
  transition: background 0.15s ease, color 0.15s ease;

  & + .stance-opt::before {
    content: '';
    position: absolute;
    left: 0;
    top: 25%;
    bottom: 25%;
    width: 1px;
    background: rgba(255, 255, 255, 0.14);
  }

  &.on {
    background: rgba(255, 255, 255, 0.18);
    color: #fff;

    &::before,
    & + .stance-opt::before {
      opacity: 0;
    }
  }

  &:hover {
    color: #fff;
  }
}

.stance-caret {
  position: absolute;
  left: 50%;
  top: 100%;
  width: 10px;
  height: 6px;
  margin-left: -5px;
  background: rgba(45, 45, 48, 0.94);
  clip-path: polygon(0 0, 100% 0, 50% 100%);
}

@keyframes stance-in {
  from {
    opacity: 0;
    transform: translateX(-50%) translateY(4px);
  }
  to {
    opacity: 1;
    transform: translateX(-50%) translateY(0);
  }
}

.face {
  position: absolute;
  left: 0;
  top: 0;
  backface-visibility: hidden;
  overflow: hidden;
}

.spine-face {
  width: var(--bw);
  height: var(--bh);
  transform: none;
  background: #1a1a1a;
  border-radius: 1px 0 0 0;
  overflow: hidden;
  box-shadow: inset 1px 0 0 rgba(255, 255, 255, 0.06);

  img {
    width: 100%;
    height: 100%;
    object-fit: fill;
    object-position: center center;
    display: block;
    user-select: none;
    pointer-events: none;
  }
}

.spine-gloss {
  position: absolute;
  inset: 0;
  background: linear-gradient(
    90deg,
    rgba(255, 255, 255, 0.08) 0%,
    transparent 28%,
    transparent 78%,
    rgba(0, 0, 0, 0.12) 100%
  );
  pointer-events: none;
}

.cover-front-idle {
  width: var(--cw);
  height: var(--bh);
  border-radius: 1px;
  background: #1a1a1a;
  box-shadow: 0 1px 3px rgba(0, 0, 0, 0.2);
  overflow: hidden;

  img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    display: block;
  }
}

.cover-spine-mini {
  width: var(--bw);
  height: var(--bh);
  left: 0;
  transform-origin: left center;
  transform: rotateY(-90deg);
  background: linear-gradient(90deg, #2a2a2a, #555 45%, #1f1f1f);
}

/* 平躺：书脊横放朝外，贴搁板 */
.flat-slab {
  position: absolute;
  inset: 0;
  border-radius: 1px;
  overflow: hidden;
  background: #1a1a1a;
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.1),
    inset 0 -1px 0 rgba(0, 0, 0, 0.35),
    0 1px 3px rgba(20, 20, 30, 0.16);
}

/* 按竖书脊原尺寸再整体 -90°，铺满扁盒 */
.flat-spine-rot {
  position: absolute;
  left: 50%;
  top: 50%;
  width: var(--bw);
  height: var(--bh);
  transform: translate(-50%, -50%) rotate(-90deg);
  transform-origin: center center;
  pointer-events: none;

  img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    object-position: center;
    display: block;
    user-select: none;
  }
}

.flat-page-edge {
  position: absolute;
  left: 0;
  right: 0;
  top: 0;
  height: 2px;
  background: linear-gradient(180deg, #f0e6d2, #c4ae82);
  box-shadow: inset 0 1px 0 rgba(255, 255, 255, 0.35);
  pointer-events: none;
  z-index: 2;
}

.flat-spine-gloss {
  position: absolute;
  inset: 0;
  background: linear-gradient(180deg, rgba(255, 255, 255, 0.08), transparent 42%);
  pointer-events: none;
  z-index: 1;
}

.cover-face {
  width: var(--bd);
  height: var(--bh);
  left: calc(var(--bw) - 0.5px);
  transform-origin: left center;
  transform: rotateY(90deg) translateZ(0);
  background: #1a1a1a;
  box-shadow: 4px 8px 14px rgba(20, 20, 30, 0.28);
  animation: face-in 0.18s ease both;
  overflow: hidden;

  img {
    width: 108%;
    max-width: none;
    height: 100%;
    object-fit: cover;
    object-position: left center;
    display: block;
    user-select: none;
    pointer-events: none;
  }

  /* 封面远端暗边，抽出时也不出奶油竖条 */
  &::after {
    content: '';
    position: absolute;
    top: 0;
    right: 0;
    bottom: 0;
    width: 5px;
    background: linear-gradient(90deg, transparent, #141414 70%);
    pointer-events: none;
  }
}

.book.pulled .spine-face {
  transform: translateZ(0.5px);
  box-shadow:
    inset 1px 0 0 rgba(255, 255, 255, 0.1),
    inset -2px 0 0 rgba(0, 0, 0, 0.45),
    2px 6px 12px rgba(20, 20, 30, 0.22);
}

@keyframes face-in {
  from {
    opacity: 0;
  }
  to {
    opacity: 1;
  }
}

.book-shade {
  position: absolute;
  left: 10%;
  right: 10%;
  bottom: -3px;
  height: 7px;
  border-radius: 50%;
  background: rgba(20, 20, 30, 0.22);
  filter: blur(3px);
  opacity: 0.35;
  pointer-events: none;
  transition:
    transform 0.32s cubic-bezier(0.18, 0.88, 0.22, 1),
    opacity 0.32s ease,
    bottom 0.32s ease,
    filter 0.32s ease;
}

.book.pulled .book-shade {
  bottom: -16px;
  opacity: 0.72;
  transform: scaleX(1.7) scaleY(1.5);
  filter: blur(7px);
}

.book.stance-flat .book-shade {
  left: 2%;
  right: 2%;
  bottom: -2px;
  height: 4px;
  opacity: 0.2;
  transform: none;
  filter: blur(2px);
}

.book.stance-leanLeft .book-shade,
.book.stance-leanRight .book-shade {
  left: 5%;
  right: 5%;
  bottom: 0;
  height: 6px;
  opacity: 0.26;
  /* 阴影贴在搁板线上，不伸到书架下方 */
  transform: none;
  filter: blur(3px);
}

.book-ground-shadow {
  position: absolute;
  left: 8%;
  right: 8%;
  bottom: -6px;
  height: 10px;
  border-radius: 50%;
  background: rgba(25, 25, 35, 0.22);
  filter: blur(3px);
  opacity: 0.45;
  pointer-events: none;
  transition:
    transform 0.34s cubic-bezier(0.2, 0.85, 0.25, 1),
    opacity 0.34s ease,
    bottom 0.34s ease,
    filter 0.34s ease;
}

.book-ground-shadow.wide {
  left: 8%;
  right: 8%;
}

/* 搁板：在书脚之下承托，不负边距回切 */
.shelf-board {
  position: relative;
  z-index: 1;
  margin-top: 0;
  height: 28px;
  background: linear-gradient(180deg, rgba(40, 40, 55, 0.06), transparent 68%);
  border-top: 1px solid rgba(255, 255, 255, 0.65);
  pointer-events: none;
}

.shelf-ledge {
  position: relative;
  z-index: 1;
  margin-top: 0;
  height: 32px;
}

.ledge-line {
  height: 1px;
  background: rgba(60, 60, 70, 0.12);
}

.ledge-shade {
  height: 30px;
  background:
    linear-gradient(180deg, rgba(40, 40, 55, 0.1), transparent 68%),
    radial-gradient(55% 110% at 40% 0%, rgba(40, 40, 55, 0.12), transparent 70%);
}

/* ========== 展陈模式 ========== */
.showcase-block + .showcase-block {
  margin-top: 42px;
}

.showcase-row {
  gap: 16px;
  min-height: 200px;
  padding-top: 36px;
}

.cover-3d {
  position: relative;
  width: var(--cw);
  height: var(--ch);
  flex: 0 0 auto;
  cursor: pointer;
  transform-style: preserve-3d;
  z-index: 1;

  &.pulled {
    z-index: 30;
  }
}

.cover-rig {
  position: absolute;
  inset: 0;
  transform-style: preserve-3d;
  transform-origin: 50% 100%;
  transform: translate3d(0, 0, 0) rotateY(0deg);
  transition: transform 0.36s cubic-bezier(0.2, 0.85, 0.25, 1);
}

.cover-3d.pulled .cover-rig {
  transform: translate3d(0, -16px, 42px) rotateY(-12deg) rotateX(-3deg);
}

.cover-front,
.cover-spine-side,
.cover-pages {
  position: absolute;
  left: 0;
  top: 0;
  backface-visibility: hidden;
  overflow: hidden;
}

.cover-front {
  width: var(--cw);
  height: var(--ch);
  border-radius: 1px;
  box-shadow: 0 1px 2px rgba(0, 0, 0, 0.18);

  img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    display: block;
  }
}

.cover-spine-side {
  width: var(--sw);
  height: var(--ch);
  transform-origin: left center;
  transform: rotateY(-90deg);
  background: linear-gradient(90deg, #2a2a2a, #555 45%, #1f1f1f);
}

.cover-pages {
  width: 7px;
  height: calc(var(--ch) - 2px);
  left: calc(var(--cw) - 1px);
  top: 1px;
  transform-origin: left center;
  transform: rotateY(90deg);
  background: repeating-linear-gradient(
    180deg,
    #f7f4ec 0px,
    #f7f4ec 1px,
    #e8e2d4 2px
  );
}

.cover-3d.pulled .book-ground-shadow {
  bottom: -14px;
  opacity: 0.82;
  transform: scaleX(1.35);
  filter: blur(7px);
}

@media (max-width: 768px) {
  .cmbok-shelf {
    margin: -12px;
    padding: 18px 14px 48px;
  }

  .shelf-title {
    font-size: 22px;
  }

  .shelf-row-3d {
    overflow-x: auto;
    padding-bottom: 8px;
  }
}
</style>

<style lang="scss">
/* 书架页放开主区裁切，否则书上方气泡会被 .app-main overflow:hidden 吃掉 */
.app-main.shelf-overflow {
  overflow: visible;
}
</style>

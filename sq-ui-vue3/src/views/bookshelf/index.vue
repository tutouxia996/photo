<template>
  <div class="cmbok-shelf">
    <header class="shelf-top">
      <div class="shelf-top-row">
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
            v-if="userBooks.length"
            type="button"
            class="action-btn"
            :class="{ on: selectMode }"
            :title="selectMode ? '退出多选' : '多选图书'"
            @click="toggleSelectMode"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path
                fill="currentColor"
                d="M9 16.2L4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4L9 16.2z"
              />
            </svg>
            <span>{{ selectMode ? '取消多选' : '多选' }}</span>
          </button>
          <button
            v-if="selectMode"
            type="button"
            class="action-btn"
            :disabled="!selectedCount"
            title="全选 / 取消全选"
            @click="toggleSelectAll"
          >
            <span>{{ allSelected ? '取消全选' : '全选' }}</span>
          </button>
          <button
            v-if="selectMode"
            type="button"
            class="action-btn danger"
            :disabled="!selectedCount || deleting"
            title="删除选中图书"
            @click="deleteSelected"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path
                fill="currentColor"
                d="M6 19a2 2 0 0 0 2 2h8a2 2 0 0 0 2-2V7H6v12zM19 4h-3.5l-1-1h-5l-1 1H5v2h14V4z"
              />
            </svg>
            <span>{{ deleting ? '删除中…' : `删除${selectedCount ? ` (${selectedCount})` : ''}` }}</span>
          </button>
          <button
            type="button"
            class="import-btn"
            :disabled="importing || selectMode"
            title="选择本地 epub/pdf/txt 等图书并上传到服务器"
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
        <template v-if="selectMode">
          多选模式 · 点击书籍勾选 · 已选 {{ selectedCount }} 本
        </template>
        <template v-else>
          {{
            mode === 'showcase'
              ? '全部封面朝外正面展示，自适应精装网格架'
              : '全部垂直立放书脊，空间利用率高'
          }}
          · 点击书籍阅读 · 长按拖拽排序
        </template>
        <template v-if="userBooks.length">
          · 已导入 {{ userBooks.length }} 本
          <template v-if="isAdminViewer">（含全部账号）</template>
        </template>
      </p>
    </header>

    <div v-if="!books.length && mode !== 'upright'" class="shelf-empty">
      <p>书架还是空的</p>
      <p class="shelf-empty-hint">点击右上角「导入本地图书」上传到服务器，再点击书籍即可阅读</p>
    </div>

    <!-- 纯净竖立：按宽度自适应多层搁板（默认三层等高） -->
    <div v-else-if="mode === 'upright'" class="shelf-scene upright">
      <div
        v-for="(row, ri) in uprightRows"
        :key="'u' + ri"
        class="upright-block"
        :class="{ 'drop-hover': !!dragId && dragOverTarget?.shelfRow === ri }"
        :data-shelf-row="ri"
      >
      <TransitionGroup
        name="book-move"
        tag="div"
        class="shelf-row"
        @mouseleave="onRowLeave"
      >
        <div
          v-for="cell in row"
          :key="cell.book.id"
          class="book"
          :data-book-id="cell.book.id"
          :title="ownerHint(cell.book)"
          :class="bookStateClass(cell.book)"
          :style="bookCssVars(cell.book, cell.index)"
          @mouseenter="activateBook(cell.book.id)"
          @pointerdown="onBookPointerDown($event, cell.book, cell.index)"
          @contextmenu.prevent="onBookContextMenu($event, cell.book)"
        >
          <span
            v-if="selectMode"
            class="select-mark"
            :class="{ on: isSelected(cell.book.id) }"
            aria-hidden="true"
          >
            <svg v-if="isSelected(cell.book.id)" viewBox="0 0 24 24">
              <path
                fill="currentColor"
                d="M9 16.2L4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4L9 16.2z"
              />
            </svg>
          </span>
          <!-- 书本体运动层（可 3D 抽出）；交互控件不放这里，避免点不到 -->
          <div class="book-motion">
            <div class="book-cube">
              <!-- 展陈：封面朝外 -->
              <template v-if="bookStance(cell.book) === 'showcase'">
                <div class="face cover-front-idle">
                  <img
                    :src="coverUrl(cell.book)"
                    :alt="cell.book.shortTitle"
                    draggable="false"
                  />
                </div>
                <div class="face cover-spine-mini" />
              </template>
              <!-- 平躺：书脊横放朝外（竖书脊旋转，不是封面裁切） -->
              <template v-else-if="bookStance(cell.book) === 'flat'">
                <div class="flat-slab">
                  <div class="flat-spine-rot">
                    <img
                      :src="spineUrl(cell.book)"
                      :alt="cell.book.shortTitle"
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
                  <img
                    :src="spineUrl(cell.book)"
                    :alt="cell.book.shortTitle"
                    draggable="false"
                  />
                  <span class="spine-gloss" />
                </div>
                <div
                  v-if="
                    activeId === cell.book.id &&
                    (bookStance(cell.book) === 'upright' ||
                      bookStance(cell.book) === 'leanLeft' ||
                      bookStance(cell.book) === 'leanRight')
                  "
                  class="face cover-face"
                >
                  <img :src="coverUrl(cell.book)" alt="" draggable="false" />
                </div>
              </template>
            </div>
          </div>

          <!-- 交互层：右键打开摆放菜单（只跟倾斜角走，不进 3D） -->
          <div
            v-if="!selectMode"
            class="book-chrome"
            @mouseenter="activateBook(cell.book.id)"
          >
            <div
              v-show="menuId === cell.book.id"
              class="stance-pop"
              @mousedown.stop
              @click.stop
              @contextmenu.prevent
            >
              <div class="stance-pop-inner">
                <button
                  v-for="opt in STANCE_OPTIONS"
                  :key="opt.id"
                  type="button"
                  class="stance-opt"
                  :class="{
                    on: bookStance(cell.book) === opt.id,
                    disabled: !canSetStance(cell.book, opt.id)
                  }"
                  :disabled="!canSetStance(cell.book, opt.id)"
                  :title="stanceDisabledReason(cell.book, opt.id)"
                  @click.stop.prevent="setBookStance(cell.book, opt.id)"
                >
                  {{ opt.label }}
                </button>
              </div>
              <span class="stance-caret" />
            </div>
          </div>
          <div class="book-shade" />
        </div>
      </TransitionGroup>
      <div class="shelf-board" aria-hidden="true" />
      </div>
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
            :title="ownerHint(book)"
            :class="{
              pulled: !selectMode && activeId === book.id,
              selected: selectMode && isSelected(book.id)
            }"
            :style="coverCssVars(book)"
            @mouseenter="activateBook(book.id)"
            @click="onShowcaseClick(book)"
          >
            <span
              v-if="selectMode"
              class="select-mark cover"
              :class="{ on: isSelected(book.id) }"
              aria-hidden="true"
            >
              <svg v-if="isSelected(book.id)" viewBox="0 0 24 24">
                <path
                  fill="currentColor"
                  d="M9 16.2L4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4L9 16.2z"
                />
              </svg>
            </span>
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

    <BookReader
      :open="!!readingBook"
      :book="readingBook"
      @close="closeReader"
      @progress="onReaderProgress"
    />
  </div>
</template>

<script setup>
import { computed, nextTick, onMounted, onUnmounted, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import { isExternal } from '@/utils/validate'
import useUserStore from '@/store/modules/user'
import {
  deleteSimBooks,
  listSimBooks,
  sortSimBooks,
  updateSimBook,
  uploadSimBook
} from '@/api/bookshelf/book'
import {
  IMPORT_ACCEPT,
  isImportableFile,
  parseFileName,
  processLocalFile
} from './importBook'
import { isReadableExt } from './localStore'
import BookReader from './BookReader.vue'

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

/* 侧倾：倾角由与支撑几何动态求解（书脊顶/顶角刚好搁上、不穿透） */
const LEAN_DEG_MAX = 16
const LEAN_DEG_MAX_FLAT = 22
const LEAN_FLAT_TARGET_DEG = 14
const SHELF_WALL_X = 8

const userStore = useUserStore()
const userBooks = ref([])
const mode = ref(localStorage.getItem('sim-shelf-mode') || 'upright')
const activeId = ref(null)
const menuId = ref(null)
const dragId = ref(null)
const dragOverIdx = ref(-1)
const dragOverTarget = ref(null)
const dragDelta = ref({ x: 0, y: 0 })
const dragSlotW = ref(40)
const importing = ref(false)
const importProgress = ref('')
const fileInputRef = ref(null)
const readingBook = ref(null)
const selectMode = ref(false)
const selectedIds = ref(new Set())
const deleting = ref(false)
let leaveTimer = 0
let longPressTimer = 0
let pressStart = null
let lastPointer = { x: 0, y: 0 }
let pressMoved = false

const books = computed(() => userBooks.value)
const selectedCount = computed(() => selectedIds.value.size)
const allSelected = computed(
  () => userBooks.value.length > 0 && selectedIds.value.size === userBooks.value.length
)
const isAdminViewer = computed(() => {
  const roles = userStore.roles || []
  const perms = userStore.permissions || []
  return roles.includes('admin') || perms.includes('*:*:*')
})
const LONG_PRESS_MS = 420

function resolveMediaUrl(url) {
  if (!url) return ''
  if (
    isExternal(url) ||
    url.startsWith('blob:') ||
    url.startsWith('data:') ||
    url.startsWith('//')
  ) {
    return url
  }
  const base = import.meta.env.VITE_APP_BASE_API || ''
  // 已带过前缀则不再拼，避免 /dev-api/dev-api/...
  if (base && (url === base || url.startsWith(base + '/'))) return url
  return base + url
}

function parseSpineColors(raw) {
  if (Array.isArray(raw)) return raw
  if (!raw) return []
  try {
    const parsed = typeof raw === 'string' ? JSON.parse(raw) : raw
    return Array.isArray(parsed) ? parsed : []
  } catch {
    return []
  }
}

function mapServerBook(row) {
  if (!row) return null
  const bookId = row.bookId
  return {
    id: String(bookId),
    bookId,
    title: row.title || '',
    shortTitle: row.shortTitle || row.title || '',
    extension: row.extension || '',
    // 存服务端相对路径；展示时再 resolve，避免重复拼 /dev-api
    coverUrl: row.coverUrl || '',
    spineUrl: row.spineUrl || '',
    spineColors: parseSpineColors(row.spineColors),
    spineWidth: row.spineWidth ?? 18,
    spineHeight: row.spineHeight ?? 160,
    textLight: !!row.textLight,
    spineVersion: row.spineVersion ?? 9,
    fileName: row.fileName || '',
    fileSize: row.fileSize || 0,
    createdAt: row.createTime ? new Date(row.createTime).getTime() : Date.now(),
    shelfRow: Number.isFinite(Number(row.shelfRow)) ? Number(row.shelfRow) : 0,
    shelfX: Number.isFinite(Number(row.shelfX)) ? Number(row.shelfX) : 0,
    sortIndex: row.sortIndex ?? 0,
    stance: row.stance || 'upright',
    createBy: row.createBy || '',
    progressEngine: row.progressEngine || '',
    progressPage: row.progressPage || null,
    progressCfi: row.progressCfi || '',
    progressUpdatedAt: row.progressUpdatedAt || null
  }
}

function dataUrlToBlob(dataUrl) {
  if (!dataUrl || typeof dataUrl !== 'string') return null
  if (!dataUrl.startsWith('data:')) return null
  const comma = dataUrl.indexOf(',')
  if (comma < 0) return null
  const meta = dataUrl.slice(0, comma)
  const b64 = dataUrl.slice(comma + 1)
  const mimeMatch = /data:(.*?);base64/i.exec(meta)
  const mime = (mimeMatch && mimeMatch[1]) || 'image/png'
  const bin = atob(b64)
  const arr = new Uint8Array(bin.length)
  for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i)
  return new Blob([arr], { type: mime })
}

function isSelected(id) {
  return selectedIds.value.has(id)
}

function toggleSelectMode() {
  selectMode.value = !selectMode.value
  selectedIds.value = new Set()
  menuId.value = null
  if (selectMode.value) {
    dragId.value = null
    document.body.classList.remove('shelf-dragging')
  }
}

function toggleSelectAll() {
  if (allSelected.value) {
    selectedIds.value = new Set()
    return
  }
  selectedIds.value = new Set(userBooks.value.map((b) => b.id))
}

function toggleBookSelected(id) {
  const next = new Set(selectedIds.value)
  if (next.has(id)) next.delete(id)
  else next.add(id)
  selectedIds.value = next
}

function onShowcaseClick(book) {
  if (selectMode.value) {
    toggleBookSelected(book.id)
    return
  }
  openReader(book)
}

async function deleteSelected() {
  const ids = [...selectedIds.value]
  if (!ids.length || deleting.value) return
  try {
    await ElMessageBox.confirm(
      `确定删除选中的 ${ids.length} 本图书？此操作不可恢复。`,
      '删除图书',
      { type: 'warning', confirmButtonText: '删除', cancelButtonText: '取消' }
    )
  } catch {
    return
  }

  deleting.value = true
  try {
    const bookIds = ids
      .map((id) => {
        const b = userBooks.value.find((x) => x.id === id)
        return b?.bookId
      })
      .filter(Boolean)
    await deleteSimBooks(bookIds)
    const idSet = new Set(ids)
    userBooks.value = userBooks.value
      .filter((b) => !idSet.has(b.id))
      .map((b, i) => ({ ...b, sortIndex: i }))
    selectedIds.value = new Set()
    if (!userBooks.value.length) selectMode.value = false
    await resolveUnstableLeans()
    ElMessage.success(ids.length === 1 ? '已删除 1 本' : `已删除 ${ids.length} 本`)
  } catch (e) {
    console.warn('delete books failed', e)
    ElMessage.error(e?.message || '删除失败')
  } finally {
    deleting.value = false
  }
}

function bookStance(book) {
  return book?.stance || 'upright'
}

function activateBook(id) {
  if (leaveTimer) {
    clearTimeout(leaveTimer)
    leaveTimer = 0
  }
  if (activeId.value !== id) menuId.value = null
  activeId.value = id
}

/** 右键打开摆放样式菜单（再次右键同一本则关闭） */
function onBookContextMenu(e, book) {
  if (selectMode.value || !book?.id) return
  if (leaveTimer) {
    clearTimeout(leaveTimer)
    leaveTimer = 0
  }
  cancelLongPress()
  pressStart = null
  pressMoved = false
  activeId.value = book.id
  menuId.value = menuId.value === book.id ? null : book.id
}

function bookStateClass(book) {
  const stance = bookStance(book)
  const dragging = dragId.value === book.id
  const hovering =
    activeId.value === book.id && !menuId.value && !dragId.value
  const fromIdx = dragId.value
    ? userBooks.value.findIndex((b) => b.id === dragId.value)
    : -1
  const idx = userBooks.value.findIndex((b) => b.id === book.id)
  const shifting =
    !!dragId.value &&
    !dragging &&
    fromIdx >= 0 &&
    dragOverIdx.value >= 0 &&
    fromIdx !== dragOverIdx.value &&
    ((fromIdx < dragOverIdx.value && idx > fromIdx && idx <= dragOverIdx.value) ||
      (fromIdx > dragOverIdx.value && idx >= dragOverIdx.value && idx < fromIdx))
  return {
    // 竖立/左倾/右倾悬停时统一抽出；平躺与展陈用各自的轻抬
    pulled:
      !selectMode.value &&
      hovering &&
      (stance === 'upright' || stance === 'leanLeft' || stance === 'leanRight'),
    dim:
      !dragging &&
      ((selectMode.value && selectedIds.value.size > 0 && !isSelected(book.id)) ||
        (!selectMode.value && activeId.value && activeId.value !== book.id)),
    [`stance-${stance}`]: true,
    active: !selectMode.value && activeId.value === book.id,
    'menu-open': !selectMode.value && menuId.value === book.id,
    selected: selectMode.value && isSelected(book.id),
    'select-mode': selectMode.value,
    dragging: !selectMode.value && dragging,
    shifting: !selectMode.value && shifting
  }
}

function cancelLongPress() {
  if (longPressTimer) {
    clearTimeout(longPressTimer)
    longPressTimer = 0
  }
  pressStart = null
  window.removeEventListener('pointermove', onPressMove)
  window.removeEventListener('pointerup', onPressUp)
  window.removeEventListener('pointercancel', onPressUp)
  document.body.classList.remove('shelf-dragging')
}

/** 拖放到哪一层、层内水平像素位置（可落到右侧空白） */
function dropTargetFromPointer(clientX, clientY = 0) {
  const blocks = [
    ...document.querySelectorAll('.shelf-scene.upright .upright-block')
  ]
  if (!blocks.length) return { shelfRow: 0, shelfX: 16 }
  let best = blocks[0]
  let bestDist = Infinity
  for (const block of blocks) {
    const box = block.getBoundingClientRect()
    const midY = (box.top + box.bottom) / 2
    const d = Math.abs((clientY || midY) - midY)
    if (d < bestDist) {
      bestDist = d
      best = block
    }
  }
  const shelfRow = Math.max(0, Number(best.dataset.shelfRow) || 0)
  const rowEl = best.querySelector('.shelf-row')
  if (!rowEl) return { shelfRow, shelfX: 16 }
  const rowBox = rowEl.getBoundingClientRect()
  const bookW = Math.max(12, dragSlotW.value || 40)
  const grab = Math.max(0, Number(pressStart?.grabOffsetX) || bookW / 2)
  let shelfX = Math.round(clientX - rowBox.left + rowEl.scrollLeft - grab)
  const maxX = Math.max(8, Math.floor(rowBox.width - bookW - 8))
  shelfX = Math.max(8, Math.min(shelfX, maxX))
  return { shelfRow, shelfX }
}

function rebuildBooksByShelf(list) {
  const byRow = new Map()
  for (const b of list) {
    const r = Math.max(0, Number(b.shelfRow) || 0)
    if (!byRow.has(r)) byRow.set(r, [])
    byRow.get(r).push(b)
  }
  let maxR = 2
  for (const r of byRow.keys()) if (r > maxR) maxR = r
  const next = []
  for (let r = 0; r <= maxR; r++) {
    const row = byRow.get(r) || []
    row.sort(
      (a, b) =>
        (Number(a.shelfX) || 0) - (Number(b.shelfX) || 0) ||
        (Number(a.sortIndex) || 0) - (Number(b.sortIndex) || 0)
    )
    row.forEach((b, i) => {
      b.shelfRow = r
      b.shelfX = Math.max(0, Number(b.shelfX) || 0)
      b.sortIndex = i
      next.push(b)
    })
  }
  return next
}

function rowContentWidth(shelfRow = 0) {
  const rowEl = document.querySelector(
    `.shelf-scene.upright .upright-block[data-shelf-row="${shelfRow}"] .shelf-row`
  )
  const w = rowEl?.getBoundingClientRect()?.width
  if (w && w > 120) return w
  return Math.max(200, uprightShelfWidth.value || 960)
}

function bookFootprint(book) {
  return Math.max(12, estimateUprightSlot(book))
}

/** 在同层其他书之间，找最接近目标且不重叠的水平位置 */
function findNearestFreeX(desiredX, width, others, rowWidth) {
  const minX = 8
  const maxX = Math.max(minX, Math.floor(rowWidth - width - 8))
  const target = Math.max(minX, Math.min(Math.round(desiredX), maxX))
  const occupied = others
    .map((b) => {
      const L = Math.max(0, Number(b.shelfX) || 0)
      return { L, R: L + bookFootprint(b) }
    })
    .sort((a, b) => a.L - b.L)

  const collides = (x) => {
    const r = x + width
    for (const o of occupied) {
      if (x < o.R && r > o.L) return true
    }
    return false
  }
  if (!collides(target)) return target

  const gaps = []
  let cursor = minX
  for (const o of occupied) {
    const gapEnd = o.L - width
    if (gapEnd >= cursor) gaps.push([cursor, gapEnd])
    cursor = Math.max(cursor, o.R)
  }
  if (maxX >= cursor) gaps.push([cursor, maxX])

  let best = null
  let bestDist = Infinity
  for (const [gs, ge] of gaps) {
    if (ge < gs) continue
    const clamped = Math.max(gs, Math.min(target, ge))
    const dist = Math.abs(clamped - target)
    if (dist < bestDist) {
      bestDist = dist
      best = clamped
    }
  }
  // 没有够大的空隙：贴在最右一本后面（后续 resolve 再处理溢出）
  if (best == null) {
    const last = occupied[occupied.length - 1]
    return last ? Math.max(minX, last.R) : target
  }
  return best
}

/**
 * 同层从左到右消除底边重叠（仅占位宽度，不含侧倾视觉伸出）。
 * 左倾/右倾不得改动 shelfX；preferId：拖动落点优先。
 */
function resolveRowOverlaps(
  list,
  shelfRow,
  rowWidth = rowContentWidth(shelfRow),
  preferId = null
) {
  const row = list
    .filter((b) => Math.max(0, Number(b.shelfRow) || 0) === shelfRow)
    .sort((a, b) => {
      const dx = (Number(a.shelfX) || 0) - (Number(b.shelfX) || 0)
      if (Math.abs(dx) > 1) return dx
      if (preferId) {
        if (a.id === preferId) return -1
        if (b.id === preferId) return 1
      }
      return String(a.id).localeCompare(String(b.id))
    })
  let cursor = 8
  for (const b of row) {
    const x = Math.max(Number(b.shelfX) || 0, cursor)
    b.shelfX = x
    cursor = x + bookFootprint(b)
  }
  const last = row[row.length - 1]
  if (last) {
    const right = (Number(last.shelfX) || 0) + bookFootprint(last)
    if (right > rowWidth - 8) {
      let x = 8
      for (const b of row) {
        b.shelfX = x
        x += bookFootprint(b)
      }
    }
  }
}

function resolveAllRowOverlaps(list) {
  const rows = new Set(
    list.map((b) => Math.max(0, Number(b.shelfRow) || 0))
  )
  for (const r of rows) resolveRowOverlaps(list, r)
  return list
}

/** 旧数据无 shelfX 时，按原排序从左起铺开，便于自由拖放到右侧空白 */
function packMissingShelfX(list) {
  const copies = list.map((b) => ({ ...b }))
  const byRow = new Map()
  for (const b of copies) {
    const r = Math.max(0, Number(b.shelfRow) || 0)
    if (!byRow.has(r)) byRow.set(r, [])
    byRow.get(r).push(b)
  }
  for (const row of byRow.values()) {
    row.sort(
      (a, b) =>
        (Number(a.sortIndex) || 0) - (Number(b.sortIndex) || 0) ||
        String(a.id).localeCompare(String(b.id))
    )
    const allUnset = row.every((b) => !Number(b.shelfX))
    if (!allUnset) continue
    let x = 16
    for (const b of row) {
      b.shelfX = x
      x += bookFootprint(b)
    }
  }
  resolveAllRowOverlaps(copies)
  return rebuildBooksByShelf(copies)
}

function applyShelfDrop(fromId, target) {
  if (!fromId || !target) return null
  const list = userBooks.value.map((b) => ({ ...b }))
  const item = list.find((b) => b.id === fromId)
  if (!item) return null
  const shelfRow = Math.max(0, Number(target.shelfRow) || 0)
  const oldRow = Math.max(0, Number(item.shelfRow) || 0)
  const rowWidth = rowContentWidth(shelfRow)
  const w = bookFootprint(item)
  const maxX = Math.max(8, Math.floor(rowWidth - w - 8))
  const desiredX = Math.max(8, Math.min(Math.round(Number(target.shelfX) || 0), maxX))
  const centerX = desiredX + w / 2

  // 目标层其余书（已排除自己），按位置排序 —— 与旧版 at 插入一致
  const others = list
    .filter(
      (b) =>
        b.id !== fromId && Math.max(0, Number(b.shelfRow) || 0) === shelfRow
    )
    .sort(
      (a, b) =>
        (Number(a.shelfX) || 0) - (Number(b.shelfX) || 0) ||
        (Number(a.sortIndex) || 0) - (Number(b.sortIndex) || 0)
    )

  let at = others.length
  for (let i = 0; i < others.length; i++) {
    const L = Number(others[i].shelfX) || 0
    const mid = L + bookFootprint(others[i]) / 2
    if (centerX < mid) {
      at = i
      break
    }
  }

  // 旧序（同层）用于判断是否空操作
  const oldRowOrdered = list
    .filter((b) => Math.max(0, Number(b.shelfRow) || 0) === oldRow)
    .sort(
      (a, b) =>
        (Number(a.shelfX) || 0) - (Number(b.shelfX) || 0) ||
        (Number(a.sortIndex) || 0) - (Number(b.sortIndex) || 0)
    )
  const oldIdx = oldRowOrdered.findIndex((b) => b.id === fromId)

  // 落在最后一本右侧空白：自由放置，不挤进书堆
  const last = others[others.length - 1]
  const lastRight = last
    ? (Number(last.shelfX) || 0) + bookFootprint(last)
    : 8
  const emptyRight = !others.length || desiredX >= lastRight + 2

  if (emptyRight) {
    if (
      oldRow === shelfRow &&
      Math.abs((Number(item.shelfX) || 0) - desiredX) < 3
    ) {
      return null
    }
    item.shelfRow = shelfRow
    item.shelfX = desiredX
    resolveRowOverlaps(list, shelfRow, rowWidth, fromId)
    if (oldRow !== shelfRow) {
      resolveRowOverlaps(list, oldRow, rowContentWidth(oldRow))
    }
    return rebuildBooksByShelf(list)
  }

  // 顺序未变：仍可在左右邻书之间的空隙里平移贴紧（否则会弹回原地）
  if (oldRow === shelfRow && oldIdx === at) {
    const prev = at > 0 ? others[at - 1] : null
    const next = others[at] || null
    const minX = prev
      ? (Number(prev.shelfX) || 0) + bookFootprint(prev)
      : 8
    const maxPlace = next
      ? Math.max(minX, (Number(next.shelfX) || 0) - w)
      : maxX
    const placeX = Math.max(minX, Math.min(desiredX, maxPlace))
    if (Math.abs((Number(item.shelfX) || 0) - placeX) < 3) return null
    item.shelfRow = shelfRow
    item.shelfX = placeX
    resolveRowOverlaps(list, shelfRow, rowWidth, fromId)
    return rebuildBooksByShelf(list)
  }

  // 顺序变化：插到 at，并尽量贴靠落点两侧
  item.shelfRow = shelfRow
  const prevN = at > 0 ? others[at - 1] : null
  const nextN = others[at] || null
  const minIns = prevN
    ? (Number(prevN.shelfX) || 0) + bookFootprint(prevN)
    : 8
  const maxIns = nextN
    ? Math.max(minIns, (Number(nextN.shelfX) || 0) - w)
    : maxX
  item.shelfX = Math.max(minIns, Math.min(desiredX, maxIns))
  resolveRowOverlaps(list, shelfRow, rowWidth, fromId)
  if (oldRow !== shelfRow) {
    resolveRowOverlaps(list, oldRow, rowContentWidth(oldRow))
  }
  return rebuildBooksByShelf(list)
}

function booksOnSameRow(book, list = userBooks.value) {
  const row = Math.max(0, Number(book?.shelfRow) || 0)
  return list
    .filter((b) => Math.max(0, Number(b.shelfRow) || 0) === row)
    .slice()
    .sort(
      (a, b) =>
        (Number(a.shelfX) || 0) - (Number(b.shelfX) || 0) ||
        (Number(a.sortIndex) || 0) - (Number(b.sortIndex) || 0)
    )
}

function spatialNeighbors(book, list = userBooks.value) {
  const row = booksOnSameRow(book, list)
  const i = row.findIndex((b) => b.id === book.id)
  return {
    prev: i > 0 ? row[i - 1] : null,
    next: i >= 0 && i < row.length - 1 ? row[i + 1] : null,
    indexInRow: i,
    row
  }
}

function persistShelfLayout(list) {
  return sortSimBooks(
    list.map((b) => ({
      bookId: b.bookId,
      sortIndex: b.sortIndex,
      shelfRow: b.shelfRow,
      shelfX: b.shelfX
    }))
  )
}

async function openReader(book) {
  if (!book) return
  if (menuId.value) {
    menuId.value = null
    return
  }
  const ext = String(book.extension || '').toLowerCase()
  const imageExts = new Set(['jpg', 'jpeg', 'png', 'webp', 'gif'])
  if (!isReadableExt(ext) && !imageExts.has(ext)) {
    ElMessage.warning(`暂不支持阅读 .${ext || '?'}，请导入 PDF / EPUB / MOBI / TXT`)
    return
  }
  if (!book.bookId) {
    ElMessage.warning('图书未同步到服务器，请重新导入')
    return
  }
  readingBook.value = book
  menuId.value = null
}

function closeReader() {
  readingBook.value = null
}

function onReaderProgress(payload) {
  if (!payload?.bookId) return
  const idx = userBooks.value.findIndex((b) => b.bookId === payload.bookId)
  if (idx < 0) return
  const cur = userBooks.value[idx]
  // 只改书架列表元数据；阅读中勿替换 readingBook，否则会触发重绘闪烁
  userBooks.value.splice(idx, 1, {
    ...cur,
    progressEngine: payload.engine || cur.progressEngine || '',
    progressPage: payload.page || null,
    progressCfi: payload.foliateCfi || '',
    progressUpdatedAt: payload.updatedAt
      ? new Date(payload.updatedAt).toISOString()
      : new Date().toISOString()
  })
}

function onBookPointerDown(e, book, idx) {
  if (e.button !== 0) return
  if (e.target.closest?.('.stance-pop')) return
  // 左键按下时若菜单开着，先关掉，避免松手被当成「点了菜单外」而误开阅读
  if (menuId.value && menuId.value !== book.id) menuId.value = null
  cancelLongPress()
  pressMoved = false
  lastPointer = { x: e.clientX, y: e.clientY }
  pressStart = {
    x: e.clientX,
    y: e.clientY,
    id: book.id,
    idx,
    book,
    grabOffsetX: 0
  }
  // 多选模式：短按勾选，不进入拖拽
  if (!selectMode.value) {
    longPressTimer = window.setTimeout(() => {
      longPressTimer = 0
      if (!pressStart || pressStart.id !== book.id) return
      pressStart.x = lastPointer.x
      pressStart.y = lastPointer.y
      dragDelta.value = { x: 0, y: 0 }
      dragId.value = book.id
      dragOverIdx.value = idx
      const node = document.querySelector(
        `.shelf-scene.upright [data-book-id="${book.id}"]`
      )
      const rect = node?.getBoundingClientRect()
      dragSlotW.value = rect ? rect.width : 40
      pressStart.grabOffsetX = rect
        ? Math.max(0, lastPointer.x - rect.left)
        : dragSlotW.value / 2
      dragOverTarget.value = {
        shelfRow: Number(book.shelfRow) || 0,
        shelfX: Number(book.shelfX) || 16
      }
      menuId.value = null
      activeId.value = book.id
      document.body.classList.add('shelf-dragging')
    }, LONG_PRESS_MS)
  }
  window.addEventListener('pointermove', onPressMove)
  window.addEventListener('pointerup', onPressUp)
  window.addEventListener('pointercancel', onPressUp)
}

function onPressMove(e) {
  lastPointer = { x: e.clientX, y: e.clientY }
  if (!pressStart) return
  if (!dragId.value) {
    const dx = e.clientX - pressStart.x
    const dy = e.clientY - pressStart.y
    if (dx * dx + dy * dy > 64) {
      pressMoved = true
      cancelLongPress()
    }
    return
  }
  e.preventDefault()
  dragDelta.value = {
    x: e.clientX - pressStart.x,
    y: e.clientY - pressStart.y
  }
  dragOverTarget.value = dropTargetFromPointer(e.clientX, e.clientY)
}

async function onPressUp() {
  const wasDragging = !!dragId.value
  const fromId = dragId.value
  const target = dragOverTarget.value
  const clickBook = !wasDragging && !pressMoved && pressStart?.book ? pressStart.book : null
  const menuWasOpen = menuId.value === clickBook?.id
  dragId.value = null
  dragOverIdx.value = -1
  dragOverTarget.value = null
  dragDelta.value = { x: 0, y: 0 }
  cancelLongPress()
  if (wasDragging) {
    const list = applyShelfDrop(fromId, target)
    if (!list) return
    userBooks.value = list
    try {
      await persistShelfLayout(list)
    } catch (err) {
      console.warn('persist order failed', err)
      ElMessage.error('排序保存失败')
    }
    await resolveUnstableLeans()
    return
  }
  // 短按：多选勾选 / 打开阅读
  if (clickBook) {
    if (selectMode.value) {
      toggleBookSelected(clickBook.id)
      return
    }
    if (menuWasOpen) {
      menuId.value = null
      return
    }
    await openReader(clickBook)
  }
}

/** 可倚靠：任意邻书均可（含平躺） */
function isLeanSupport(book) {
  return !!book
}

/** 视觉底边左右缘（与 CSS 槽宽一致，勿用含 padding 的 footprint） */
function bookVisualLeft(book) {
  return Math.max(0, Number(book.shelfX) || 0)
}

function bookVisualWidth(book) {
  const stance = bookStance(book)
  if (stance === 'flat') return Math.max(48, Number(book.spineHeight) || 160)
  if (stance === 'showcase') {
    return Math.max(72, Math.round((Number(book.spineHeight) || 160) * 0.68))
  }
  return Math.max(8, Number(book.spineWidth) || 18)
}

function bookVisualRight(book) {
  return bookVisualLeft(book) + bookVisualWidth(book)
}

function leanSupportBook(book, side, list = userBooks.value) {
  const { prev, next } = spatialNeighbors(book, list)
  return side === 'left' ? prev : next
}

/**
 * 本书与支撑之间的底边空隙。
 * 双方对倾时各用一半，避免两边都按全隙伸出而顶穿。
 */
function leanSupportGap(book, side, list = userBooks.value) {
  const support = leanSupportBook(book, side, list)
  if (side === 'left') {
    if (!support) return bookVisualLeft(book) - SHELF_WALL_X
    let gap = bookVisualLeft(book) - bookVisualRight(support)
    if (bookStance(support) === 'leanRight') gap *= 0.5
    return gap
  }
  if (!support) return Number.POSITIVE_INFINITY
  let gap = bookVisualLeft(support) - bookVisualRight(book)
  if (bookStance(support) === 'leanLeft') gap *= 0.5
  return gap
}

/**
 * 外侧底角旋转后，书脊顶相对直立右/左缘的水平伸出
 * reach = h·sinθ − w·(1−cosθ)（与 CSS transform-origin 外底角一致）
 */
function leanTipReachPx(book, deg) {
  const h = Math.max(40, Number(book.spineHeight) || 160)
  const w = Math.max(8, Number(book.spineWidth) || 18)
  const r = (Math.max(0, Number(deg) || 0) * Math.PI) / 180
  return Math.max(0, h * Math.sin(r) - w * (1 - Math.cos(r)))
}

function leanTipHeightPx(book, deg) {
  const h = Math.max(40, Number(book.spineHeight) || 160)
  const r = (Math.max(0, Number(deg) || 0) * Math.PI) / 180
  return h * Math.cos(r)
}

function leanSupportContactHeight(support) {
  if (!support) return 240
  const stance = bookStance(support)
  if (stance === 'flat') return Math.max(12, Number(support.spineWidth) || 18)
  if (stance === 'showcase') return Math.max(40, Number(support.spineHeight) || 160)
  return Math.max(40, Number(support.spineHeight) || 160)
}

/**
 * 斜靠平躺时：倾角 θ 对应的「底边应留空隙」。
 * 外底角旋转后，靠近平躺一侧的书缘恰好过近端顶角：
 * gap = flatH·tanθ − w·(1−cosθ)
 * （书缘贴顶角、不切进平躺书身）
 */
function flatLeanNeedGapPx(book, deg, flatH) {
  const w = Math.max(8, Number(book.spineWidth) || 18)
  const r = (Math.max(0, Number(deg) || 0) * Math.PI) / 180
  const h = Math.max(8, Number(flatH) || 18)
  return Math.max(0, h * Math.tan(r) - w * (1 - Math.cos(r)))
}

/**
 * 斜靠平躺书：由底边空隙反解倾角，使书缘刚好搁在近端顶角上（不穿透）。
 */
function solveLeanOnFlatDeg(book, support, side) {
  if (!support || bookStance(support) !== 'flat') return null
  const flatH = leanSupportContactHeight(support)
  const gap =
    side === 'left'
      ? bookVisualLeft(book) - bookVisualRight(support)
      : bookVisualLeft(support) - bookVisualRight(book)
  const g = Math.max(0, gap)
  const maxDeg = LEAN_DEG_MAX_FLAT
  if (flatLeanNeedGapPx(book, maxDeg, flatH) < g - 0.5) return null

  let lo = 0
  let hi = maxDeg
  for (let i = 0; i < 28; i++) {
    const mid = (lo + hi) / 2
    if (flatLeanNeedGapPx(book, mid, flatH) >= g) hi = mid
    else lo = mid
  }
  return Math.max(0, Math.min(maxDeg, hi))
}

/**
 * 求刚好搭上支撑的倾角：
 * - 竖立/展陈：书脊顶水平伸出 = 底边空隙
 * - 平躺：搁在近端顶角上 θ = atan(水平距 / 平躺厚)
 */
function solveLeanAngleDeg(book, support, gap) {
  if (support && bookStance(support) === 'flat') {
    const stance = bookStance(book)
    const side = stance === 'leanLeft' ? 'left' : 'right'
    return solveLeanOnFlatDeg(book, support, side)
  }

  const maxDeg = LEAN_DEG_MAX
  const g = Math.max(0, Number(gap) || 0)
  if (leanTipReachPx(book, maxDeg) < g - 0.5) return null

  let lo = 0
  let hi = maxDeg
  for (let i = 0; i < 28; i++) {
    const mid = (lo + hi) / 2
    if (leanTipReachPx(book, mid) >= g) hi = mid
    else lo = mid
  }
  return Math.max(0, Math.min(maxDeg, hi))
}

/** 当前侧倾角：按与邻书真实几何动态计算 */
function leanAngleDeg(book) {
  const stance = bookStance(book)
  if (stance !== 'leanLeft' && stance !== 'leanRight') return 0
  const side = stance === 'leanLeft' ? 'left' : 'right'
  const list = books.value
  const support = leanSupportBook(book, side, list)
  const gap = leanSupportGap(book, side, list)
  if (!Number.isFinite(gap) || gap < -1) return 0
  if (!support && side === 'right') return 0
  const solved = solveLeanAngleDeg(book, support, gap)
  return solved == null ? 0 : solved
}

/** 竖立支撑的自然侧倾目标角（平躺走顶角几何，不走此值） */
function preferredLeanDeg(support) {
  if (support && bookStance(support) === 'flat') return 0
  return 10
}

/**
 * 只移动正在侧倾的书：
 * - 靠平躺：底边贴近平躺端（小缝），书身搁上顶角
 * - 靠竖立：底边空隙 = tipReach(目标角)，书脊顶搁上侧棱
 * 不推动邻书，并夹紧避免底边重叠。
 */
function settleLeanerToSupport(list, book) {
  if (mode.value !== 'upright') return
  const stance = bookStance(book)
  if (stance !== 'leanLeft' && stance !== 'leanRight') return
  const side = stance === 'leanLeft' ? 'left' : 'right'
  const support = leanSupportBook(book, side, list)
  const foot = bookFootprint(book)
  const vw = Math.max(8, Number(book.spineWidth) || 18)
  const { prev, next } = spatialNeighbors(book, list)

  // —— 斜靠平躺：底边空隙 = flatLeanNeedGap(目标角)，书缘搁顶角、不切进 ——
  if (support && bookStance(support) === 'flat') {
    const flatH = leanSupportContactHeight(support)
    const need = Math.max(
      2,
      Math.ceil(flatLeanNeedGapPx(book, LEAN_FLAT_TARGET_DEG, flatH))
    )
    if (stance === 'leanLeft') {
      let x = bookVisualRight(support) + need
      const maxX = next
        ? (Number(next.shelfX) || 0) - foot
        : Number.POSITIVE_INFINITY
      x = Math.min(maxX, x)
      book.shelfX = Math.round(Math.max(SHELF_WALL_X, x))
      return
    }
    // leanRight onto flat
    let x = bookVisualLeft(support) - need - vw
    const minX = prev
      ? (Number(prev.shelfX) || 0) + bookFootprint(prev)
      : SHELF_WALL_X
    x = Math.max(minX, x)
    book.shelfX = Math.round(x)
    return
  }

  const prefer = preferredLeanDeg(support)
  const need = Math.max(2, Math.ceil(leanTipReachPx(book, prefer)))

  if (stance === 'leanRight') {
    if (!support) return
    const supportL = bookVisualLeft(support)
    let x = supportL - need - vw
    const minX = prev
      ? (Number(prev.shelfX) || 0) + bookFootprint(prev)
      : SHELF_WALL_X
    const maxX = (Number(support.shelfX) || 0) - foot
    if (minX > maxX) x = maxX
    else x = Math.max(minX, Math.min(maxX, x))
    book.shelfX = Math.round(x)
    return
  }

  // leanLeft onto upright / wall
  if (support) {
    const supportR = bookVisualRight(support)
    let x = supportR + need
    const minX = (Number(support.shelfX) || 0) + bookFootprint(support)
    const maxX = next
      ? (Number(next.shelfX) || 0) - foot
      : Number.POSITIVE_INFINITY
    if (minX > maxX) x = minX
    else x = Math.max(minX, Math.min(maxX, x))
    book.shelfX = Math.round(x)
    return
  }
  const maxX = next ? (Number(next.shelfX) || 0) - foot : Number.POSITIVE_INFINITY
  book.shelfX = Math.round(Math.min(maxX, SHELF_WALL_X + need))
}

function canLeanToward(book, side, list) {
  const support = leanSupportBook(book, side, list)
  if (side === 'left' && !support) {
    const row = booksOnSameRow(book, list)
    if (row[0]?.id !== book.id) return false
    const gap = leanSupportGap(book, side, list)
    return solveLeanAngleDeg(book, null, gap) != null
  }
  if (!support || !isLeanSupport(support)) return false
  // 平躺支撑：贴端斜靠，允许当前空隙略紧（settle 会贴齐）
  if (bookStance(support) === 'flat') return true
  const gap = leanSupportGap(book, side, list)
  if (!Number.isFinite(gap) || gap < -1) return false
  return solveLeanAngleDeg(book, support, gap) != null
}

/** 把已侧倾的书按支撑几何重新贴靠（加载/拖放后纠偏悬空） */
function settleAllLeaningBooks(list) {
  if (mode.value !== 'upright') return list
  const leaners = list.filter((b) => {
    const s = bookStance(b)
    return s === 'leanLeft' || s === 'leanRight'
  })
  // 先右倾从右往左、左倾从左往右，减少互相挤压
  leaners
    .filter((b) => bookStance(b) === 'leanRight')
    .sort((a, b) => (Number(b.shelfX) || 0) - (Number(a.shelfX) || 0))
    .forEach((b) => settleLeanerToSupport(list, b))
  leaners
    .filter((b) => bookStance(b) === 'leanLeft')
    .sort((a, b) => (Number(a.shelfX) || 0) - (Number(b.shelfX) || 0))
    .forEach((b) => settleLeanerToSupport(list, b))
  return list
}

/**
 * 侧倾必须朝有依靠的一侧倒下（物理常识）：
 * - 左倾：左侧有书，或本层最左靠墙且够得着
 * - 右倾：右侧必须有书且书脊顶够得着
 */
function canLeanLeftAt(idx, list) {
  if (idx < 0 || idx >= list.length) return false
  if (mode.value === 'upright') return canLeanToward(list[idx], 'left', list)
  return idx === 0 || isLeanSupport(list[idx - 1])
}

function canLeanRightAt(idx, list) {
  if (idx < 0 || idx >= list.length) return false
  if (mode.value === 'upright') return canLeanToward(list[idx], 'right', list)
  return isLeanSupport(list[idx + 1])
}

function canSetStance(book, stance) {
  if (!STANCE_IDS.includes(stance)) return false
  const list = userBooks.value
  const idx = list.findIndex((b) => b.id === book.id)
  if (idx < 0) return false
  if (stance === 'leanLeft') return canLeanLeftAt(idx, list)
  if (stance === 'leanRight') return canLeanRightAt(idx, list)
  return true
}

function stanceDisabledReason(book, stance) {
  if (canSetStance(book, stance)) return ''
  if (stance === 'leanLeft' || stance === 'leanRight') {
    const side = stance === 'leanLeft' ? 'left' : 'right'
    const list = userBooks.value
    const support = leanSupportBook(book, side, list)
    if (stance === 'leanRight' && !support) return '右侧没有可倚靠的书，无法右倾'
    if (stance === 'leanLeft' && !support) {
      const row = booksOnSameRow(book, list)
      if (row[0]?.id !== book.id) return '左侧没有可倚靠的书或书架左端，无法左倾'
    }
    const gap = leanSupportGap(book, side, list)
    if (gap < -1) return '与邻书底边重叠，请先分开再倾斜'
    if (!Number.isFinite(gap) || solveLeanAngleDeg(book, support, gap) == null) {
      return '离支撑太远，侧倾够不着，会摔倒'
    }
    return stance === 'leanLeft' ? '无法左倾' : '无法右倾'
  }
  return ''
}

/**
 * 侧倾失稳 → 平躺：倾靠侧既没有邻书、也不在对应书架端
 */
async function resolveUnstableLeans() {
  const list = userBooks.value
  if (!list.length) return
  const changed = []
  for (let i = 0; i < list.length; i++) {
    const book = list[i]
    const s = book.stance || 'upright'
    let next = s
    // 失稳（无支撑或够不着）→ 摔倒平躺
    if (s === 'leanLeft' && !canLeanLeftAt(i, list)) next = 'flat'
    if (s === 'leanRight' && !canLeanRightAt(i, list)) next = 'flat'
    if (next !== s) changed.push({ book, stance: next })
  }
  for (const { book, stance } of changed) {
    const idx = userBooks.value.findIndex((b) => b.id === book.id)
    if (idx < 0) continue
    const updated = { ...userBooks.value[idx], stance }
    userBooks.value.splice(idx, 1, updated)
    try {
      if (updated.bookId) await updateSimBook(updated.bookId, { stance })
    } catch (e) {
      console.warn('resolve lean failed', e)
    }
  }
  // 侧倾书按支撑几何重新贴靠（消除悬空/大缝）；失稳变平躺时再消底边重叠
  const layoutList = userBooks.value.map((b) => ({ ...b }))
  const before = new Map(layoutList.map((b) => [b.id, Number(b.shelfX) || 0]))
  settleAllLeaningBooks(layoutList)
  if (changed.some((c) => c.stance === 'flat')) {
    resolveAllRowOverlaps(layoutList)
  }
  const rebuilt = rebuildBooksByShelf(layoutList)
  const moved = rebuilt.some(
    (b) => (Number(b.shelfX) || 0) !== (before.get(b.id) || 0)
  )
  if (!changed.length && !moved) return
  userBooks.value = rebuilt
  if (moved) {
    try {
      await persistShelfLayout(rebuilt)
    } catch (e) {
      console.warn('persist after lean resolve failed', e)
    }
  }
}

async function setBookStance(book, stance) {
  if (!STANCE_IDS.includes(stance)) return
  if (!canSetStance(book, stance)) {
    const tip = stanceDisabledReason(book, stance)
    if (tip) ElMessage.warning(tip)
    return
  }
  activateBook(book.id)
  menuId.value = null
  const idx = userBooks.value.findIndex((b) => b.id === book.id)
  if (idx < 0) return
  const next = { ...userBooks.value[idx], stance }
  userBooks.value.splice(idx, 1, next)
  try {
    if (next.bookId) await updateSimBook(next.bookId, { stance })
  } catch (e) {
    console.warn('save stance failed', e)
    ElMessage.error('摆放保存失败')
  }

  const list = userBooks.value.map((b) => ({ ...b }))
  const row = Math.max(0, Number(next.shelfRow) || 0)
  const target = list.find((b) => b.id === next.id)

  if ((stance === 'leanLeft' || stance === 'leanRight') && target) {
    // 只挪本册到「书脊顶刚好搁上」的自然距离；不推邻书
    settleLeanerToSupport(list, target)
    userBooks.value = rebuildBooksByShelf(list)
    try {
      await persistShelfLayout(userBooks.value)
    } catch (e) {
      console.warn('persist after lean settle failed', e)
    }
  } else if (stance === 'flat' || stance === 'showcase') {
    resolveRowOverlaps(list, row)
    userBooks.value = rebuildBooksByShelf(list)
    try {
      await persistShelfLayout(userBooks.value)
    } catch (e) {
      console.warn('persist after stance failed', e)
    }
  }
  await resolveUnstableLeans()
}

function onRowLeave() {
  if (leaveTimer) clearTimeout(leaveTimer)
  leaveTimer = window.setTimeout(() => {
    activeId.value = null
    menuId.value = null
    leaveTimer = 0
  }, 160)
}

function onShelfResize() {
  measureShelfLayout()
}

onMounted(async () => {
  // 避免布局 overflow:hidden 裁切书上方摆放气泡
  document.querySelector('.app-main')?.classList.add('shelf-overflow')
  window.addEventListener('resize', onShelfResize)
  try {
    const res = await listSimBooks()
    const rows = Array.isArray(res.data) ? res.data : []
    const mapped = rows.map(mapServerBook).filter(Boolean)
    const beforeX = new Map(mapped.map((b) => [b.id, Number(b.shelfX) || 0]))
    const packed = packMissingShelfX(mapped)
    userBooks.value = packed
    if (packed.some((b) => (Number(b.shelfX) || 0) !== (beforeX.get(b.id) || 0))) {
      try {
        await persistShelfLayout(packed)
      } catch (err) {
        console.warn('persist shelfX failed', err)
      }
    }
    await resolveUnstableLeans()
  } catch (e) {
    console.warn('load bookshelf failed', e)
    ElMessage.error(e?.message || '加载书架失败')
  }
  await nextTick()
  measureShelfLayout()
})

onUnmounted(() => {
  if (leaveTimer) clearTimeout(leaveTimer)
  cancelLongPress()
  window.removeEventListener('resize', onShelfResize)
  document.querySelector('.app-main')?.classList.remove('shelf-overflow')
})

function setMode(next) {
  mode.value = next
  localStorage.setItem('sim-shelf-mode', next)
  activeId.value = null
  menuId.value = null
  nextTick(() => measureShelfLayout())
}

function coverUrl(book) {
  if (book.coverUrl) return resolveMediaUrl(book.coverUrl)
  return covers[book.cover] || ''
}

function spineUrl(book) {
  if (book.spineUrl) return resolveMediaUrl(book.spineUrl)
  const url = spines[book.spineImage] || coverUrl(book)
  if (!url || typeof url !== 'string') return url
  return url.includes('?') ? `${url}&v=spine9` : `${url}?v=spine9`
}

/** 书顶水平伸出（与 leanTipReachPx 一致） */
function leanTipX(book) {
  return Math.ceil(leanTipReachPx(book, leanAngleDeg(book)))
}

/**
 * 非 upright 流式排布时的间距；upright 绝对定位不用此值（--lean-gap 置 0）
 */
function leanGapAfter(book, index) {
  const next = books.value[index + 1]
  if (!next) return 1
  if (mode.value === 'upright' && !sameUprightRow(index, index + 1)) return 1
  const a = bookStance(book)
  const b = bookStance(next)
  const tipA = leanTipX(book)
  const tipB = leanTipX(next)

  if (a === 'leanRight' && b === 'flat') {
    const deg = leanAngleDeg(book)
    return Math.max(3, Math.ceil(book.spineWidth * Math.sin((deg * Math.PI) / 180)))
  }
  if (a === 'flat' && b === 'leanLeft') {
    const deg = leanAngleDeg(next)
    return Math.max(3, Math.ceil(next.spineWidth * Math.sin((deg * Math.PI) / 180)))
  }
  if (a === 'leanLeft' && b === 'flat') {
    const deg = leanAngleDeg(book)
    return Math.max(3, Math.ceil(book.spineWidth * Math.sin((deg * Math.PI) / 180)))
  }
  if (a === 'flat' && b === 'leanRight') {
    const deg = leanAngleDeg(next)
    return Math.max(3, Math.ceil(next.spineWidth * Math.sin((deg * Math.PI) / 180)))
  }
  if (a === 'flat' || b === 'flat') return 2

  if (a === 'leanRight' && b === 'showcase') return Math.max(4, Math.round(tipA * 0.92))
  if (a === 'showcase' && b === 'leanLeft') return Math.max(4, Math.round(tipB * 0.92))
  if (a === 'leanLeft' && b === 'showcase') return Math.max(4, Math.round(tipA * 0.5))
  if (a === 'showcase' && b === 'leanRight') return Math.max(4, Math.round(tipB * 0.5))
  if (a === 'showcase' || b === 'showcase') return 4

  if (a === 'leanRight' && b === 'leanRight') return 0
  if (a === 'leanLeft' && b === 'leanLeft') return 0
  if (a === 'leanLeft' && b === 'leanRight') return 0
  if (a === 'leanRight' && b === 'leanLeft') return Math.max(4, Math.round((tipA + tipB) * 0.9))
  if (a === 'leanRight') return Math.max(3, Math.round(tipA * 0.9))
  if (b === 'leanLeft') return Math.max(3, Math.round(tipB * 0.9))
  return 1
}

/** 平躺/展陈左右外边距：旁有侧倾时取消，贴齐端头 */
function sidePad(book, index) {
  const stance = bookStance(book)
  if (stance !== 'flat' && stance !== 'showcase') {
    return { left: 0, right: 0 }
  }
  const prev = index > 0 ? books.value[index - 1] : null
  const next = books.value[index + 1]
  const leanish = (b) => {
    if (!b) return false
    const s = bookStance(b)
    return s === 'leanLeft' || s === 'leanRight'
  }
  const base = stance === 'flat' ? 2 : 4
  if (stance === 'flat') {
    return {
      left: leanish(prev) ? 0 : base,
      right: leanish(next) ? 0 : base
    }
  }
  return { left: base, right: base }
}

function bookCssVars(book, index = 0) {
  // 书块进深 ≈ 封面可见宽度；抽出侧倾时露出侧面
  const depth = Math.max(48, Math.round(book.spineHeight * 0.48))
  const stance = bookStance(book)
  // 展陈封面宽高比约 2:3，过窄会被 cover 裁切显得不全
  const coverW = Math.max(72, Math.round(book.spineHeight * 0.68))
  // 平躺：书脊横放——宽=书高、高=书脊厚
  const flatW = book.spineHeight
  const flatH = Math.max(12, book.spineWidth)
  const leanGap = leanGapAfter(book, index)
  const pad = sidePad(book, index)
  const leanDeg = leanAngleDeg(book)
  // 外底角下沉量：抬起后旋转，最低点贴搁板；shelfX 不变
  const leanLift =
    stance === 'leanLeft' || stance === 'leanRight'
      ? Math.ceil(book.spineWidth * Math.sin((leanDeg * Math.PI) / 180))
      : 0
  const vars = {
    '--bw': book.spineWidth + 'px',
    '--bh': book.spineHeight + 'px',
    '--bd': depth + 'px',
    '--cw': coverW + 'px',
    '--flat-w': flatW + 'px',
    '--flat-h': flatH + 'px',
    '--lean-gap': leanGap + 'px',
    '--lean-lift': leanLift + 'px',
    '--side-l': pad.left + 'px',
    '--side-r': pad.right + 'px',
    '--lean':
      stance === 'leanLeft' ? `-${leanDeg}deg` : stance === 'leanRight' ? `${leanDeg}deg` : '0deg',
    '--drag-x': '0px',
    '--drag-y': '0px',
    '--shift-x': '0px'
  }
  if (mode.value === 'upright') {
    vars['--shelf-x'] = Math.max(0, Number(book.shelfX) || 16) + 'px'
    vars['--lean-gap'] = '0px'
    vars['--shift-x'] = '0px'
  }
  if (dragId.value === book.id) {
    vars['--drag-x'] = dragDelta.value.x + 'px'
    vars['--drag-y'] = dragDelta.value.y + 'px'
  } else if (dragId.value && mode.value !== 'upright') {
    const fromIdx = userBooks.value.findIndex((b) => b.id === dragId.value)
    const toIdx = dragOverIdx.value
    const gap = dragSlotW.value + 6
    if (fromIdx >= 0 && toIdx >= 0 && fromIdx !== toIdx) {
      if (fromIdx < toIdx && index > fromIdx && index <= toIdx) {
        vars['--shift-x'] = -gap + 'px'
      } else if (fromIdx > toIdx && index >= toIdx && index < fromIdx) {
        vars['--shift-x'] = gap + 'px'
      }
    }
  }
  return vars
}

function coverCssVars(book) {
  // 展陈网格：按书脊高度估封面，宽高比约 2:3，避免裁切
  const ch = Math.max(160, Math.round(book.spineHeight * 0.92))
  const cw = Math.max(110, Math.round(ch * 0.68))
  return {
    '--cw': cw + 'px',
    '--ch': ch + 'px',
    '--sw': Math.max(10, Math.round(book.spineWidth * 0.55)) + 'px'
  }
}

/** 展陈每排本数：按货架可用宽度估算，避免写死 6 本导致明明空着也掉到下一层 */
const showcasePerRow = ref(8)
/** 竖立模式可用搁板宽度（随窗口变化） */
const uprightShelfWidth = ref(960)

function estimateUprightSlot(book) {
  const stance = bookStance(book)
  if (stance === 'flat') return Math.max(48, Number(book.spineHeight) || 160) + 6
  if (stance === 'showcase') {
    return Math.max(72, Math.round((Number(book.spineHeight) || 160) * 0.68)) + 8
  }
  return Math.max(14, Number(book.spineWidth) || 18) + 4
}

function measureShowcasePerRow() {
  const scene = document.querySelector('.shelf-scene.showcase')
  if (!scene) return
  const w = scene.clientWidth || 0
  if (w < 200) return
  // 封面约 110~150 宽 + gap 16；按偏瘦估算尽量多排，仍留一点余量
  const slot = 126 + 16
  showcasePerRow.value = Math.max(4, Math.floor((w - 8) / slot))
}

function measureUprightShelfWidth() {
  const scene =
    document.querySelector('.shelf-scene.upright') ||
    document.querySelector('.cmbok-shelf')
  if (!scene) return
  const w = scene.clientWidth || 0
  if (w < 200) return
  uprightShelfWidth.value = w
}

function measureShelfLayout() {
  measureShowcasePerRow()
  measureUprightShelfWidth()
}

const showcaseRows = computed(() => {
  const n = Math.max(1, showcasePerRow.value)
  const rows = []
  const list = books.value
  for (let i = 0; i < list.length; i += n) rows.push(list.slice(i, i + n))
  return rows
})

/** 竖立：按图书自己的 shelfRow 分层（可拖到空层）；默认三层搁板 */
const uprightRows = computed(() => {
  const list = books.value
  let maxR = 2
  for (const b of list) {
    const r = Math.max(0, Number(b.shelfRow) || 0)
    if (r > maxR) maxR = r
  }
  const rows = []
  for (let r = 0; r <= maxR; r++) {
    const cells = []
    list.forEach((book, index) => {
      if ((Number(book.shelfRow) || 0) === r) cells.push({ book, index })
    })
    cells.sort(
      (a, b) =>
        (Number(a.book.shelfX) || 0) - (Number(b.book.shelfX) || 0) ||
        (a.book.sortIndex ?? a.index) - (b.book.sortIndex ?? b.index)
    )
    rows.push(cells)
  }
  return rows
})

function sameUprightRow(a, b) {
  const ba = books.value[a]
  const bb = books.value[b]
  if (!ba || !bb) return false
  return Math.max(0, Number(ba.shelfRow) || 0) === Math.max(0, Number(bb.shelfRow) || 0)
}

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
  let lastError = ''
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
        const dup = userBooks.value.find(
          (b) =>
            String(b.title || '').toLowerCase() === title.toLowerCase() &&
            String(b.extension || '').toLowerCase() === ext &&
            (!isAdminViewer.value || b.createBy === userStore.name)
        )
        if (dup) {
          skipped++
          continue
        }
        const localMeta = await processLocalFile(file)
        const fd = new FormData()
        fd.append('file', file, file.name)
        const coverBlob = dataUrlToBlob(localMeta.coverUrl)
        const spineBlob = dataUrlToBlob(localMeta.spineUrl)
        if (coverBlob) fd.append('cover', coverBlob, 'cover.png')
        if (spineBlob) fd.append('spine', spineBlob, 'spine.png')
        fd.append('title', localMeta.title || title)
        fd.append('shortTitle', localMeta.shortTitle || '')
        fd.append('extension', localMeta.extension || ext)
        fd.append('spineWidth', String(localMeta.spineWidth || 18))
        fd.append('spineHeight', String(localMeta.spineHeight || 160))
        fd.append('textLight', localMeta.textLight ? 'true' : 'false')
        fd.append('spineVersion', String(localMeta.spineVersion || 9))
        fd.append('stance', 'upright')
        fd.append('shelfRow', '0')
        const row0 = userBooks.value.filter((b) => (Number(b.shelfRow) || 0) === 0)
        let nextX = 16
        for (const b of row0) {
          nextX = Math.max(nextX, (Number(b.shelfX) || 0) + bookFootprint(b))
        }
        const provisional = {
          spineWidth: localMeta.spineWidth || 18,
          spineHeight: localMeta.spineHeight || 160,
          stance: 'upright'
        }
        nextX = findNearestFreeX(
          nextX,
          bookFootprint(provisional),
          row0,
          rowContentWidth(0)
        )
        fd.append('shelfX', String(nextX))
        if (localMeta.spineColors?.length) {
          fd.append('spineColors', JSON.stringify(localMeta.spineColors))
        }
        const res = await uploadSimBook(fd, { showActionLoading: false })
        const mapped = mapServerBook(res.data)
        if (!mapped) throw new Error('上传成功但未返回图书信息')
        mapped.shelfRow = 0
        mapped.shelfX = nextX
        mapped.sortIndex = row0.length
        const nextList = [mapped, ...userBooks.value.map((b) => ({ ...b }))]
        resolveRowOverlaps(nextList, 0)
        userBooks.value = rebuildBooksByShelf(nextList)
        imported++
      } catch (err) {
        console.warn('import failed', file.name, err)
        failed++
        lastError = err?.message || String(err)
      }
    }
  } finally {
    importing.value = false
    importProgress.value = ''
  }

  if (imported) await resolveUnstableLeans()

  const parts = []
  if (imported) {
    parts.push(imported === 1 ? '已导入 1 本' : `已导入 ${imported} 本`)
  }
  if (skipped) parts.push(`${skipped} 本已在书架`)
  if (failed) {
    parts.push(`${failed} 本导入失败`)
    if (lastError) parts.push(lastError.slice(0, 80))
  }
  if (!parts.length) parts.push('导入失败')
  ElMessage({
    type: imported ? 'success' : failed && !skipped ? 'error' : 'warning',
    message: parts.join('，'),
    duration: failed ? 4500 : 2500
  })
}

function ownerHint(book) {
  if (!isAdminViewer.value || !book?.createBy) return book?.shortTitle || book?.title || ''
  return `${book.shortTitle || book.title || ''} · ${book.createBy}`
}
</script>

<style scoped lang="scss">
.cmbok-shelf {
  --ink: #1c1c1e;
  --muted: #8e8e93;
  --bg0: #f7f7f8;
  --bg1: #ffffff;
  min-height: calc(100vh - 84px);
  /* 左右/底部拉满；顶部不要负 margin，否则会顶进 TagsView 把导航遮住 */
  margin: 0 -20px -20px;
  padding: 20px 36px 80px;
  /* 贴近 Cmbok 书架主区：近白、少花纹 */
  background: #f6f6f7;
  color: var(--ink);
  font-family: "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif;
  /* 只用 clip 横向，避免 overflow-x:hidden 把 overflow-y 算成 auto 裁切气泡 */
  overflow-x: clip;
  overflow-y: visible;
  position: relative;
  z-index: 0;
}

.shelf-top {
  margin-bottom: 28px;
  position: relative;
  z-index: 1;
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
  flex-wrap: wrap;
  max-width: min(100%, 520px);
  justify-content: flex-end;
}

.action-btn {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 34px;
  padding: 0 12px;
  border: 1px solid rgba(0, 0, 0, 0.08);
  border-radius: 999px;
  background: #fff;
  color: #1c1c1e;
  font-size: 13px;
  font-weight: 600;
  cursor: pointer;
  box-shadow: 0 4px 14px rgba(0, 0, 0, 0.05);
  transition: opacity 0.2s ease, transform 0.2s ease, background 0.2s ease;

  svg {
    width: 14px;
    height: 14px;
  }

  &:hover:not(:disabled) {
    transform: translateY(-1px);
  }

  &.on {
    background: #111;
    color: #fff;
    border-color: #111;
  }

  &.danger {
    color: #b42318;
    border-color: rgba(180, 35, 24, 0.18);
  }

  &.danger:hover:not(:disabled) {
    background: #fff5f4;
  }

  &:disabled {
    opacity: 0.4;
    cursor: not-allowed;
    transform: none;
  }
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
    cursor: not-allowed;
  }
}

.select-mark {
  position: absolute;
  top: -8px;
  left: 50%;
  z-index: 8;
  width: 20px;
  height: 20px;
  margin-left: -10px;
  border-radius: 50%;
  border: 2px solid rgba(255, 255, 255, 0.95);
  background: rgba(28, 28, 30, 0.35);
  box-shadow: 0 4px 12px rgba(0, 0, 0, 0.18);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  pointer-events: none;

  svg {
    width: 14px;
    height: 14px;
    color: #fff;
  }

  &.on {
    background: #111;
  }

  &.cover {
    top: 8px;
    left: 8px;
    margin-left: 0;
  }
}

.book.selected .book-motion,
.cover-3d.selected .cover-rig {
  outline: 2px solid #111;
  outline-offset: 2px;
}

.book.select-mode {
  cursor: pointer;
}

.file-input {
  display: none;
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

/* 竖立：三层等高，铺满可视区大致位置 */
.shelf-scene.upright {
  display: flex;
  flex-direction: column;
  min-height: calc(100vh - 220px);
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

.shelf-scene.upright .upright-block {
  flex: 1 1 0;
  display: flex;
  flex-direction: column;
  min-height: 0;
}

.shelf-scene.upright .upright-block .shelf-row {
  flex: 1 1 auto;
  min-height: 0;
  height: 100%;
  padding-top: 48px;
  padding-left: 0;
  padding-right: 0;
  box-sizing: border-box;
}

/* 竖立自由摆放：按 shelfX 绝对定位，可留在右侧空白 */
.shelf-scene.upright .book {
  position: absolute;
  left: var(--shelf-x, 16px);
  bottom: 0;
  margin-right: 0;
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
  touch-action: none;
  user-select: none;

  &.shifting {
    transform: translate3d(var(--shift-x), 0, 0);
    transition: transform 0.3s cubic-bezier(0.22, 0.82, 0.25, 1);
  }

  &.dragging {
    z-index: 200;
    cursor: grabbing;
    opacity: 1;
    pointer-events: none;
    /* 跟手拖拽：直接跟鼠标位移，不做过渡 */
    transform: translate3d(var(--drag-x), var(--drag-y), 0) scale(1.06);
    transition: none !important;
    filter: drop-shadow(0 16px 28px rgba(20, 20, 30, 0.28));
    will-change: transform;

    .stance-pop {
      opacity: 0;
      pointer-events: none;
    }
  }

  /* 静置同级：互不遮挡靠间距，不靠谁压谁 */
  &.stance-flat {
    width: var(--flat-w);
    height: var(--flat-h);
    margin-left: var(--side-l, 2px);
    margin-right: calc(var(--side-r, 2px) + var(--lean-gap, 0px));
    z-index: 2;
    perspective: none;
  }

  &.stance-showcase {
    width: var(--cw);
    height: var(--bh);
    margin-left: var(--side-l, 4px);
    margin-right: calc(var(--side-r, 4px) + var(--lean-gap, 0px));
    z-index: 2;
    perspective: 720px;
  }

  /* 倾斜：槽宽=书脊宽；切勿写 margin:0，否则会清掉 --lean-gap */
  &.stance-leanLeft,
  &.stance-leanRight {
    width: var(--bw);
    margin-left: 0;
    margin-right: var(--lean-gap, 2px);
    z-index: 2;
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

/*
 * 倾斜：绕外侧底角旋转并 lean-lift，贴邻书底边不挪 shelfX。
 */
.book.stance-leanLeft .book-motion {
  left: 0;
  bottom: 0;
  transform: translateY(calc(-1 * var(--lean-lift, 0px))) rotateZ(var(--lean));
  transform-origin: 100% 100%;
}

.book.stance-leanRight .book-motion {
  left: 0;
  bottom: 0;
  transform: translateY(calc(-1 * var(--lean-lift, 0px))) rotateZ(var(--lean));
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
  transform-style: preserve-3d;
}

/* 竖立抽出：上浮 + 前伸 + 侧转露封面 */
.book.pulled.stance-upright .book-motion,
.book.pulled:not(.stance-leanLeft):not(.stance-leanRight):not(.stance-flat):not(.stance-showcase)
  .book-motion {
  transform: translate3d(0, -14px, 40px) rotateY(-22deg) rotateX(-4deg);
}

/* 左/右倾抽出：上浮 + 侧转露侧面 */
.book.pulled.stance-leanLeft .book-motion {
  transform: translate3d(0, calc(-14px - var(--lean-lift, 0px)), 36px) rotateZ(var(--lean))
    rotateY(-20deg) rotateX(-3deg);
  transform-origin: 100% 100%;
}

.book.pulled.stance-leanRight .book-motion {
  transform: translate3d(0, calc(-14px - var(--lean-lift, 0px)), 36px) rotateZ(var(--lean))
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
  transform: translateY(calc(-1 * var(--lean-lift, 0px))) rotateZ(var(--lean));
  transform-origin: 100% 100%;
}

.book.stance-leanRight .book-chrome {
  left: 0;
  bottom: 0;
  transform: translateY(calc(-1 * var(--lean-lift, 0px))) rotateZ(var(--lean));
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
  transform: translate3d(0, calc(-14px - var(--lean-lift, 0px)), 0) rotateZ(var(--lean));
}

.book.active.stance-leanRight .book-chrome {
  transform: translate3d(0, calc(-14px - var(--lean-lift, 0px)), 0) rotateZ(var(--lean));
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

/* ===== 右键摆放菜单（浮在书上方） ===== */
.stance-pop {
  position: absolute;
  left: 50%;
  bottom: calc(100% + 10px);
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

  &:hover:not(:disabled) {
    color: #fff;
  }

  &.disabled,
  &:disabled {
    opacity: 0.36;
    cursor: not-allowed;
    color: rgba(255, 255, 255, 0.42);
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
  position: absolute;
  left: 0;
  top: 0;
  width: var(--cw);
  height: var(--bh);
  border-radius: 1px;
  background: #1a1a1a;
  box-shadow:
    0 1px 3px rgba(0, 0, 0, 0.2),
    2px 0 6px rgba(0, 0, 0, 0.12);
  overflow: hidden;
  transform: translateZ(0.5px);

  img {
    width: 100%;
    height: 100%;
    object-fit: contain;
    object-position: center center;
    display: block;
    background: #1a1a1a;
  }
}

.cover-spine-mini {
  position: absolute;
  width: var(--bw);
  height: var(--bh);
  left: 0;
  top: 0;
  transform-origin: left center;
  transform: rotateY(-90deg) translateZ(0);
  background: linear-gradient(90deg, #2a2a2a, #555 45%, #1f1f1f);
  box-shadow: inset -1px 0 0 rgba(0, 0, 0, 0.35);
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

/* 搁板：只做承托阴影，不再盖住书脚（否则展陈/竖立会像悬空） */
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

/* ========== 竖立多层搁板 ========== */
.upright-block + .upright-block {
  margin-top: 8px;
}

.shelf-scene.upright .upright-block .shelf-board {
  flex: 0 0 auto;
}

.shelf-scene.upright .upright-block.drop-hover {
  background: linear-gradient(
    180deg,
    rgba(90, 120, 200, 0.06),
    rgba(90, 120, 200, 0.02) 70%,
    transparent
  );
  outline: 1px dashed rgba(90, 120, 200, 0.35);
  outline-offset: -4px;
  border-radius: 8px;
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
  background: #1a1a1a;
  box-shadow: 0 1px 2px rgba(0, 0, 0, 0.18);

  img {
    width: 100%;
    height: 100%;
    object-fit: contain;
    object-position: center center;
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
    margin: 0 -12px -12px;
    padding: 16px 14px 48px;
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

/* 松手落位：TransitionGroup FLIP */
.book-move-move {
  transition: transform 0.34s cubic-bezier(0.22, 0.82, 0.25, 1);
}

.book.dragging.book-move-move {
  transition: none;
}

/* 长按拖拽时禁止选中；其它书用 shift 平滑让位 */
body.shelf-dragging {
  cursor: grabbing !important;
  user-select: none !important;
}

body.shelf-dragging .book:not(.dragging) {
  transition: transform 0.3s cubic-bezier(0.22, 0.82, 0.25, 1);
}
</style>

const DB_NAME = 'sim-bookshelf'
const DB_VER = 2
const STORE = 'books'
const FILE_STORE = 'files'

function openDb() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VER)
    req.onupgradeneeded = () => {
      const db = req.result
      if (!db.objectStoreNames.contains(STORE)) {
        db.createObjectStore(STORE, { keyPath: 'id' })
      }
      if (!db.objectStoreNames.contains(FILE_STORE)) {
        db.createObjectStore(FILE_STORE, { keyPath: 'id' })
      }
    }
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}

async function withTx(storeNames, mode, fn) {
  const db = await openDb()
  return new Promise((resolve, reject) => {
    const names = Array.isArray(storeNames) ? storeNames : [storeNames]
    const tx = db.transaction(names, mode)
    let result
    try {
      result = fn(tx)
    } catch (e) {
      reject(e)
      db.close()
      return
    }
    tx.oncomplete = () => {
      db.close()
      resolve(result)
    }
    tx.onerror = () => {
      db.close()
      reject(tx.error)
    }
  })
}

/** Vue 响应式 Proxy / 嵌套数组不能直接进 IndexedDB，写入前打成纯 JSON */
function toPlain(value) {
  return JSON.parse(JSON.stringify(value))
}

export async function listLocalBooks() {
  const db = await openDb()
  return new Promise((resolve, reject) => {
    const tx = db.transaction(STORE, 'readonly')
    const req = tx.objectStore(STORE).getAll()
    req.onsuccess = () => {
      db.close()
      const rows = req.result || []
      rows.sort(
        (a, b) =>
          (a.sortIndex ?? a.createdAt ?? 0) - (b.sortIndex ?? b.createdAt ?? 0)
      )
      resolve(rows)
    }
    req.onerror = () => {
      db.close()
      reject(req.error)
    }
  })
}

export async function putLocalBook(book) {
  const plain = toPlain(book)
  return withTx(STORE, 'readwrite', (tx) => {
    tx.objectStore(STORE).put(plain)
  })
}

export async function deleteLocalBook(id) {
  return withTx([STORE, FILE_STORE], 'readwrite', (tx) => {
    tx.objectStore(STORE).delete(id)
    tx.objectStore(FILE_STORE).delete(id)
  })
}

export async function clearAllLocalBooks() {
  return withTx([STORE, FILE_STORE], 'readwrite', (tx) => {
    tx.objectStore(STORE).clear()
    tx.objectStore(FILE_STORE).clear()
  })
}

export async function findLocalByTitleExt(title, ext) {
  const all = await listLocalBooks()
  const t = String(title || '').toLowerCase()
  const e = String(ext || '').toLowerCase()
  return all.find(
    (b) =>
      String(b.title || '').toLowerCase() === t &&
      String(b.extension || '').toLowerCase() === e
  )
}

/** 保存原文文件（Blob），与书籍元数据分库存储 */
export async function putLocalFile(id, fileOrBlob, meta = {}) {
  // 拷成独立 Blob，避免 File / 响应式包装导致 DataCloneError
  const type =
    (fileOrBlob && fileOrBlob.type) || meta.mimeType || 'application/octet-stream'
  const blob =
    fileOrBlob instanceof Blob
      ? fileOrBlob.slice(0, fileOrBlob.size, type)
      : new Blob([fileOrBlob], { type })
  const record = {
    id: String(id),
    blob,
    mimeType: String(type),
    fileName: String(meta.fileName || ''),
    extension: String(meta.extension || ''),
    size: blob.size || 0,
    updatedAt: Date.now()
  }
  return withTx(FILE_STORE, 'readwrite', (tx) => {
    tx.objectStore(FILE_STORE).put(record)
  })
}

export async function getLocalFile(id) {
  const db = await openDb()
  return new Promise((resolve, reject) => {
    const tx = db.transaction(FILE_STORE, 'readonly')
    const req = tx.objectStore(FILE_STORE).get(id)
    let row = null
    req.onsuccess = () => {
      row = req.result || null
    }
    tx.oncomplete = () => {
      db.close()
      resolve(row)
    }
    tx.onerror = () => {
      db.close()
      reject(tx.error)
    }
  })
}

export async function hasLocalFile(id) {
  const row = await getLocalFile(id)
  return !!(row && row.blob)
}

export const READABLE_EXTS = new Set([
  'pdf',
  'epub',
  'txt',
  'rtf',
  'mobi',
  'azw',
  'azw3',
  'fb2'
])

export function isReadableExt(ext) {
  return READABLE_EXTS.has(String(ext || '').toLowerCase())
}

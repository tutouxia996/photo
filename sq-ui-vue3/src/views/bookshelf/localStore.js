const DB_NAME = 'sim-bookshelf'
const DB_VER = 1
const STORE = 'books'

function openDb() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VER)
    req.onupgradeneeded = () => {
      const db = req.result
      if (!db.objectStoreNames.contains(STORE)) {
        db.createObjectStore(STORE, { keyPath: 'id' })
      }
    }
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}

async function withStore(mode, fn) {
  const db = await openDb()
  return new Promise((resolve, reject) => {
    const tx = db.transaction(STORE, mode)
    const store = tx.objectStore(STORE)
    let result
    try {
      result = fn(store)
    } catch (e) {
      reject(e)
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
  return withStore('readwrite', (store) => store.put(book))
}

export async function deleteLocalBook(id) {
  return withStore('readwrite', (store) => store.delete(id))
}

export async function clearAllLocalBooks() {
  return withStore('readwrite', (store) => store.clear())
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

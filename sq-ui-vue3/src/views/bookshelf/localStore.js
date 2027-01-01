/** 可读扩展名（原文在服务端，本地仅保留格式判断） */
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

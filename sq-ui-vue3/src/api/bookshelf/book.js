import request from '@/utils/request'

/** 书架图书列表（本人；超管全部） */
export function listSimBooks() {
  return request({
    url: '/bookshelf/book/list',
    method: 'get'
  })
}

/** 上传图书：file + cover + spine + 元数据字段 */
export function uploadSimBook(formData, options = {}) {
  return request({
    url: '/bookshelf/book/upload',
    method: 'post',
    headers: {
      'Content-Type': 'multipart/form-data',
      repeatSubmit: false
    },
    data: formData,
    timeout: 600000,
    showActionLoading: options.showActionLoading === true,
    actionLoadingText: options.actionLoadingText || '正在上传图书…',
    onUploadProgress: options.onUploadProgress
  })
}

/** 更新摆放等元数据 */
export function updateSimBook(bookId, data) {
  return request({
    url: '/bookshelf/book/' + bookId,
    method: 'put',
    data
  })
}

/** 保存阅读进度（页码 / EPUB CFI） */
export function updateSimBookProgress(bookId, data) {
  return request({
    url: '/bookshelf/book/' + bookId + '/progress',
    method: 'put',
    data,
    // 翻页频繁，关闭全局遮罩与防重复提交
    headers: { repeatSubmit: false },
    showActionLoading: false,
    silent: true,
    timeout: 30000
  })
}

/** 批量排序 */
export function sortSimBooks(items) {
  return request({
    url: '/bookshelf/book/sort',
    method: 'put',
    data: { items }
  })
}

export function deleteSimBook(bookId) {
  return request({
    url: '/bookshelf/book/' + bookId,
    method: 'delete'
  })
}

export function deleteSimBooks(bookIds) {
  return request({
    url: '/bookshelf/book/batch',
    method: 'delete',
    data: { bookIds }
  })
}

/** 鉴权下载原文，返回 Blob */
export function fetchSimBookContent(bookId) {
  return request({
    url: '/bookshelf/book/' + bookId + '/content',
    method: 'get',
    responseType: 'blob',
    timeout: 600000,
    showActionLoading: false
  })
}

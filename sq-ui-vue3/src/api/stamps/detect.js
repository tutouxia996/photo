import request from '@/utils/request'

/**
 * 后端模型检测票面区域。失败时 reject，由调用方回退本地启发式。
 * @param {File|Blob} file
 */
export function detectStamps(file) {
  const fd = new FormData()
  fd.append('file', file, file.name || 'stamp.jpg')
  return request({
    url: '/stamps/mine/detect',
    method: 'post',
    data: fd,
    headers: {
      'Content-Type': 'multipart/form-data',
      repeatSubmit: false
    },
    // 服务不可用时静默回退，不弹全局错误
    silent: true,
    showActionLoading: false,
    timeout: 90000
  })
}

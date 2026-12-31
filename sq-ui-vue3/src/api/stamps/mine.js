import request from '@/utils/request'

export function listMyStamps(params) {
  return request({
    url: '/stamps/mine/list',
    method: 'get',
    params
  })
}

export function getMyStamp(stampId) {
  return request({
    url: '/stamps/mine/' + stampId,
    method: 'get'
  })
}

export function addMyStamp(data) {
  return request({
    url: '/stamps/mine',
    method: 'post',
    data
  })
}

export function updateMyStamp(data) {
  return request({
    url: '/stamps/mine',
    method: 'put',
    data
  })
}

export function removeMyStamp(stampId) {
  return request({
    url: '/stamps/mine/' + stampId,
    method: 'delete'
  })
}

export function listMyStampSets() {
  return request({
    url: '/stamps/mine/sets',
    method: 'get'
  })
}

export function addMyStampSet(data) {
  return request({
    url: '/stamps/mine/sets',
    method: 'post',
    data
  })
}

export function updateMyStampSet(data) {
  return request({
    url: '/stamps/mine/sets',
    method: 'put',
    data
  })
}

export function removeMyStampSet(setId) {
  return request({
    url: '/stamps/mine/sets/' + setId,
    method: 'delete'
  })
}

/** setId 为 null 表示移出套 */
export function assignStampsToSet(stampIds, setId) {
  return request({
    url: '/stamps/mine/assign-set',
    method: 'put',
    data: { stampIds, setId }
  })
}

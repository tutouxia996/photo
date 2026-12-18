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

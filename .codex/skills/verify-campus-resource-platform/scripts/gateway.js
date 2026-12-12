const http = require('node:http')

const port = (name, fallback) => Number(process.env[name] || fallback)
const targets = {
  platform: { hostname: '127.0.0.1', port: port('PLATFORM_PORT', 8091) },
  seat: { hostname: '127.0.0.1', port: port('SEAT_PORT', 8092) },
  approval: { hostname: '127.0.0.1', port: port('APPROVAL_PORT', 8093) },
  repair: { hostname: '127.0.0.1', port: port('REPAIR_PORT', 8094) },
}
const gatewayPort = port('GATEWAY_PORT', 18171)

function targetFor(url) {
  const path = new URL(url, 'http://127.0.0.1').pathname
  if (path === '/health') return { ...targets.platform, path: '/actuator/health/readiness' }
  if (path.startsWith('/internal/') || path.startsWith('/actuator/')) return null
  if (path === '/api/room-applications' || path.startsWith('/api/room-applications/')) return targets.approval
  if (path === '/api/repairs' || path.startsWith('/api/repairs/')) return targets.repair
  if (/^\/api\/(rooms|seats|reservations|manage|operations)(\/|$)/.test(path)) return targets.seat
  if (path === '/api' || path.startsWith('/api/')) return targets.platform
  return null
}

http.createServer((request, response) => {
  const target = targetFor(request.url || '/')
  if (!target) {
    response.writeHead(404, { 'content-type': 'application/json; charset=utf-8' })
    response.end(JSON.stringify({ message: 'verification gateway does not expose this path' }))
    return
  }
  const headers = { ...request.headers, host: `${target.hostname}:${target.port}` }
  for (const name of ['connection', 'upgrade', 'http2-settings']) delete headers[name]
  const forwarded = http.request({
    hostname: target.hostname,
    port: target.port,
    path: target.path || request.url,
    method: request.method,
    headers,
  }, (upstream) => {
    response.writeHead(upstream.statusCode || 502, upstream.headers)
    upstream.pipe(response)
  })
  forwarded.on('error', (error) => {
    if (!response.headersSent) response.writeHead(503, { 'content-type': 'application/json; charset=utf-8' })
    response.end(JSON.stringify({ message: `backend unavailable: ${error.message}` }))
  })
  request.pipe(forwarded)
}).listen(gatewayPort, '127.0.0.1', () => {
  console.log(`verification gateway listening on http://127.0.0.1:${gatewayPort}`)
})

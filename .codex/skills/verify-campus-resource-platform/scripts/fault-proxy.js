'use strict'

const crypto = require('node:crypto')
const http = require('node:http')

function parseStrictLoopbackTarget(raw, expectedPort, label) {
  let url
  try {
    url = new URL(raw || '')
  } catch {
    throw new Error(`Invalid ${label} target URL`)
  }
  if (
    url.protocol !== 'http:' ||
    url.hostname !== '127.0.0.1' ||
    Number(url.port) !== expectedPort ||
    url.pathname !== '/' ||
    url.search !== '' ||
    url.hash !== '' ||
    url.username !== '' ||
    url.password !== ''
  ) {
    throw new Error(`${label} target must be strictly http://127.0.0.1:${expectedPort}`)
  }
  return { hostname: '127.0.0.1', port: expectedPort }
}

function parseStrictPort(raw, expectedPort, label) {
  const port = Number(raw)
  if (!Number.isInteger(port) || port !== expectedPort) {
    throw new Error(`${label} port must be ${expectedPort}`)
  }
  return port
}

const SEAT_PROXY_PORT = parseStrictPort(process.env.FAULT_PROXY_SEAT_PORT, 18192, 'seat proxy')
const APPROVAL_PROXY_PORT = parseStrictPort(
  process.env.FAULT_PROXY_APPROVAL_PORT,
  18193,
  'approval proxy',
)
const CONTROL_PORT = parseStrictPort(process.env.FAULT_PROXY_CONTROL_PORT, 18194, 'control')
const SEAT_TARGET = parseStrictLoopbackTarget(
  process.env.FAULT_PROXY_SEAT_TARGET,
  8092,
  'seat upstream',
)
const APPROVAL_TARGET = parseStrictLoopbackTarget(
  process.env.FAULT_PROXY_APPROVAL_TARGET,
  8093,
  'approval upstream',
)
const CONTROL_TOKEN = String(process.env.FAULT_PROXY_CONTROL_TOKEN || '')
if (CONTROL_TOKEN.length < 24) {
  throw new Error('FAULT_PROXY_CONTROL_TOKEN must be at least 24 characters')
}
const CONTROL_TOKEN_BUF = Buffer.from(CONTROL_TOKEN, 'utf8')

const ALLOWED_MODES = new Set([
  'drop_after_commit',
  'malformed_after_commit',
  'delay_after_commit',
  'status_override',
  'reset_before_forward',
])
const ALLOWED_TARGETS = new Set(['seat', 'approval'])
const ALLOWED_METHODS = new Set(['GET', 'PUT', 'POST', 'DELETE'])

let nextRuleSeq = 1
let nextEventSeq = 1
const rules = []
const events = []

function recordEvent(entry) {
  events.push({
    seq: nextEventSeq++,
    ts: new Date().toISOString(),
    target: entry.target,
    method: entry.method,
    path: sanitizePath(entry.path),
    ruleId: entry.ruleId ?? null,
    mode: entry.mode ?? null,
    upstreamStatus: entry.upstreamStatus ?? null,
    action: entry.action,
  })
  if (events.length > 500) {
    events.splice(0, events.length - 500)
  }
}

function sanitizePath(rawUrl) {
  try {
    return new URL(rawUrl || '/', 'http://127.0.0.1').pathname
  } catch {
    return '/'
  }
}

function cleanForwardHeaders(headers, target) {
  const out = {}
  const skip = new Set([
    'connection',
    'keep-alive',
    'proxy-authenticate',
    'proxy-authorization',
    'te',
    'trailers',
    'transfer-encoding',
    'upgrade',
    'http2-settings',
  ])
  for (const [k, v] of Object.entries(headers || {})) {
    if (!skip.has(k.toLowerCase())) {
      out[k] = v
    }
  }
  out.host = `${target.hostname}:${target.port}`
  return out
}

function matchRule(targetName, method, pathname) {
  for (const rule of rules) {
    if (rule.hits >= rule.maxHits) continue
    if (rule.target !== targetName) continue
    if (rule.method !== method) continue
    if (!pathname.includes(rule.pathIncludes)) continue
    if (rule.pathEndsWith && !pathname.endsWith(rule.pathEndsWith)) continue
    rule.hits += 1
    return rule
  }
  return null
}

function readRequestBody(req, maxBytes = 1024 * 1024) {
  return new Promise((resolve, reject) => {
    const chunks = []
    let total = 0
    req.on('data', (chunk) => {
      total += chunk.length
      if (total > maxBytes) {
        reject(new Error('Request body too large'))
        req.destroy()
        return
      }
      chunks.push(chunk)
    })
    req.on('end', () => resolve(Buffer.concat(chunks)))
    req.on('error', reject)
  })
}

function createForwardServer(targetName, target) {
  return http.createServer(async (req, res) => {
    const method = String(req.method || 'GET').toUpperCase()
    const pathname = sanitizePath(req.url)
    const rule = matchRule(targetName, method, pathname)

    let reqBody
    try {
      reqBody = await readRequestBody(req)
    } catch {
      res.destroy()
      return
    }

    if (rule && rule.mode === 'reset_before_forward') {
      recordEvent({
        target: targetName,
        method,
        path: pathname,
        ruleId: rule.id,
        mode: rule.mode,
        upstreamStatus: null,
        action: 'reset_before_forward',
      })
      res.destroy()
      return
    }

    if (rule && rule.mode === 'status_override') {
      const statusCode = rule.statusCode
      const headers = { 'Content-Type': 'application/json' }
      if (rule.retryAfter != null) {
        headers['Retry-After'] = String(rule.retryAfter)
      }
      const payload =
        typeof rule.responseBody === 'string'
          ? rule.responseBody
          : JSON.stringify(
              rule.responseBody ?? {
                code: `PROXY_HTTP_${statusCode}`,
                message: 'Injected fault response',
              },
            )
      const buf = Buffer.from(payload, 'utf8')
      headers['Content-Length'] = String(buf.length)
      recordEvent({
        target: targetName,
        method,
        path: pathname,
        ruleId: rule.id,
        mode: rule.mode,
        upstreamStatus: null,
        action: `status_override:${statusCode}`,
      })
      res.writeHead(statusCode, headers)
      res.end(buf)
      return
    }

    const forwardHeaders = cleanForwardHeaders(req.headers, target)
    forwardHeaders['content-length'] = String(reqBody.length)

    const upstreamReq = http.request(
      {
        hostname: target.hostname,
        port: target.port,
        path: req.url,
        method,
        headers: forwardHeaders,
        timeout: 15_000,
      },
      (upstreamRes) => {
        const chunks = []
        upstreamRes.on('data', (chunk) => chunks.push(chunk))
        upstreamRes.on('end', () => {
          const upstreamBody = Buffer.concat(chunks)
          const upstreamStatus = upstreamRes.statusCode || 502

          if (rule && upstreamStatus >= 200 && upstreamStatus < 300) {
            if (rule.mode === 'drop_after_commit') {
              recordEvent({
                target: targetName,
                method,
                path: pathname,
                ruleId: rule.id,
                mode: rule.mode,
                upstreamStatus,
                action: 'dropped_after_commit',
              })
              res.destroy()
              return
            }
            if (rule.mode === 'malformed_after_commit') {
              recordEvent({
                target: targetName,
                method,
                path: pathname,
                ruleId: rule.id,
                mode: rule.mode,
                upstreamStatus,
                action: 'malformed_after_commit',
              })
              const malformed = Buffer.from('{"malformed":', 'utf8')
              res.writeHead(200, {
                'Content-Type': 'application/json',
                'Content-Length': String(malformed.length),
              })
              res.end(malformed)
              return
            }
            if (rule.mode === 'delay_after_commit') {
              recordEvent({
                target: targetName,
                method,
                path: pathname,
                ruleId: rule.id,
                mode: rule.mode,
                upstreamStatus,
                action: `delay_after_commit:${rule.delayMs}ms`,
              })
              const timer = setTimeout(() => {
                if (!res.destroyed && !res.writableEnded) {
                  const outHeaders = { ...upstreamRes.headers }
                  delete outHeaders['transfer-encoding']
                  outHeaders['content-length'] = String(upstreamBody.length)
                  res.writeHead(upstreamStatus, outHeaders)
                  res.end(upstreamBody)
                }
              }, rule.delayMs)
              res.on('close', () => clearTimeout(timer))
              return
            }
          }

          if (rule) {
            recordEvent({
              target: targetName,
              method,
              path: pathname,
              ruleId: rule.id,
              mode: rule.mode,
              upstreamStatus,
              action: 'passthrough_non_2xx',
            })
          }
          const outHeaders = { ...upstreamRes.headers }
          delete outHeaders['transfer-encoding']
          outHeaders['content-length'] = String(upstreamBody.length)
          res.writeHead(upstreamStatus, outHeaders)
          res.end(upstreamBody)
        })
      },
    )

    upstreamReq.on('error', () => {
      if (rule) {
        recordEvent({
          target: targetName,
          method,
          path: pathname,
          ruleId: rule.id,
          mode: rule.mode,
          upstreamStatus: null,
          action: 'upstream_error',
        })
      }
      if (!res.headersSent && !res.destroyed) {
        res.writeHead(503, { 'Content-Type': 'application/json' })
        res.end(JSON.stringify({ code: 'UPSTREAM_UNAVAILABLE', message: 'Upstream unavailable' }))
      }
    })
    upstreamReq.on('timeout', () => {
      upstreamReq.destroy()
    })
    upstreamReq.end(reqBody)
  })
}

function authorizedControl(req) {
  const supplied = String(req.headers['x-fault-control-token'] || '')
  const suppliedBuf = Buffer.from(supplied, 'utf8')
  if (suppliedBuf.length !== CONTROL_TOKEN_BUF.length) return false
  return crypto.timingSafeEqual(suppliedBuf, CONTROL_TOKEN_BUF)
}

function sendJson(res, status, payload) {
  const body = Buffer.from(JSON.stringify(payload), 'utf8')
  res.writeHead(status, {
    'Content-Type': 'application/json',
    'Content-Length': String(body.length),
  })
  res.end(body)
}

const controlServer = http.createServer(async (req, res) => {
  const method = String(req.method || 'GET').toUpperCase()
  const pathname = sanitizePath(req.url)

  if (method === 'GET' && pathname === '/health') {
    const activeRules = rules.filter((r) => r.hits < r.maxHits).length
    sendJson(res, 200, {
      status: 'UP',
      activeRules,
      eventCount: events.length,
    })
    return
  }

  if (!authorizedControl(req)) {
    sendJson(res, 403, { error: 'Forbidden' })
    return
  }

  if (method === 'GET' && pathname === '/rules') {
    sendJson(res, 200, { rules })
    return
  }

  if (method === 'DELETE' && pathname === '/rules') {
    rules.length = 0
    sendJson(res, 200, { cleared: true })
    return
  }

  if (method === 'POST' && pathname === '/rules') {
    try {
      const raw = (await readRequestBody(req, 32 * 1024)).toString('utf8')
      const spec = JSON.parse(raw || '{}')
      const target = String(spec.target || '')
      const ruleMethod = String(spec.method || '').toUpperCase()
      const mode = String(spec.mode || '')
      const pathIncludes = String(spec.pathIncludes || '')
      const pathEndsWith = spec.pathEndsWith ? String(spec.pathEndsWith) : null
      const maxHits = Number(spec.maxHits ?? 1)

      if (!ALLOWED_TARGETS.has(target)) throw new Error('Invalid target')
      if (!ALLOWED_METHODS.has(ruleMethod)) throw new Error('Invalid method')
      if (!ALLOWED_MODES.has(mode)) throw new Error('Invalid mode')
      if (!pathIncludes || pathIncludes.length > 200) throw new Error('pathIncludes is required')
      if (!Number.isInteger(maxHits) || maxHits < 1 || maxHits > 5) {
        throw new Error('maxHits must be an integer between 1 and 5')
      }

      const statusCode = spec.statusCode != null ? Number(spec.statusCode) : 503
      if (mode === 'status_override' && (!Number.isInteger(statusCode) || statusCode < 400 || statusCode > 599)) {
        throw new Error('statusCode must be 400..599')
      }
      const delayMs = spec.delayMs != null ? Number(spec.delayMs) : 8000
      if (mode === 'delay_after_commit' && (!Number.isInteger(delayMs) || delayMs < 100 || delayMs > 15000)) {
        throw new Error('delayMs must be 100..15000')
      }

      const rule = {
        id: spec.id ? String(spec.id).slice(0, 64) : `rule-${nextRuleSeq++}`,
        target,
        method: ruleMethod,
        pathIncludes,
        pathEndsWith,
        mode,
        maxHits,
        hits: 0,
        statusCode,
        responseBody: spec.responseBody ?? null,
        retryAfter: spec.retryAfter != null ? String(spec.retryAfter) : null,
        delayMs,
      }
      rules.push(rule)
      sendJson(res, 201, rule)
    } catch (err) {
      sendJson(res, 400, { error: err instanceof Error ? err.message : 'Invalid rule' })
    }
    return
  }

  if (method === 'GET' && pathname === '/events') {
    sendJson(res, 200, { events })
    return
  }

  if (method === 'DELETE' && pathname === '/events') {
    events.length = 0
    sendJson(res, 200, { cleared: true })
    return
  }

  sendJson(res, 404, { error: 'Not found' })
})

const seatServer = createForwardServer('seat', SEAT_TARGET)
const approvalServer = createForwardServer('approval', APPROVAL_TARGET)

let remaining = 3
function onListening() {
  remaining -= 1
  if (remaining === 0) {
    process.stdout.write(
      `fault_proxy_ready=true seat=127.0.0.1:${SEAT_PROXY_PORT} approval=127.0.0.1:${APPROVAL_PROXY_PORT} control=127.0.0.1:${CONTROL_PORT}\n`,
    )
  }
}

seatServer.listen(SEAT_PROXY_PORT, '127.0.0.1', onListening)
approvalServer.listen(APPROVAL_PROXY_PORT, '127.0.0.1', onListening)
controlServer.listen(CONTROL_PORT, '127.0.0.1', onListening)

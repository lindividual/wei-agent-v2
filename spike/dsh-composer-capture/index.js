/**
 * Host half of @local/dsh-composer-capture.
 *
 * Serves the capture routes the Client half calls:
 *   POST /composer-capture/health          -> { ok, platform }
 *   POST /composer-capture/screenshot      -> runs the system screen-capture tool
 *   GET  /composer-capture/image/<id>.png  -> the PNG the last capture produced
 *   POST /composer-capture/open-settings   -> opens the Screen Recording pane
 *
 * Why the system tool rather than a browser capture API: the Desktop shell
 * denies `getDisplayMedia` (its session installs an empty display-media
 * request handler), so a page-side capture cannot see anything but a blank
 * frame there. `/usr/sbin/screencapture` is the platform's own picker, the
 * one readers already know from Command-Shift-4: it draws the region, lets
 * space select a window, and answers with bytes. This half only classifies
 * its answer.
 */

import { spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { readFile, unlink } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

export const name = 'composer-capture'

// Route tables match a prefix only on a whole-segment boundary, so the
// registered prefix carries no trailing slash; child paths add one.
const ROUTE = '/composer-capture'
const IMAGE_ROUTE = ROUTE + '/image/'
const CAPTURE_TOOL = '/usr/sbin/screencapture'
const IMAGE_TTL_MS = 10 * 60 * 1000

/** One captured PNG, readable while the sketch overlay is open. */
const images = new Map()

function pruneImages(now = Date.now()) {
  for (const [id, image] of images) if (image.expires <= now) images.delete(id)
}

/** Read the width and height from a PNG's IHDR chunk; undefined for other bytes. */
function pngSize(bytes) {
  if (bytes.length < 24 || bytes.toString('hex', 0, 8) !== '89504e470d0a1a0a') return undefined
  return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20) }
}

function readJson(request, limit = 64 * 1024) {
  return new Promise((resolve, reject) => {
    let size = 0
    const chunks = []
    request.on('data', (chunk) => {
      size += chunk.length
      if (size > limit) {
        reject(new Error('request body is too large'))
        request.destroy()
        return
      }
      chunks.push(chunk)
    })
    request.on('end', () => {
      if (size === 0) return resolve({})
      try {
        const value = JSON.parse(Buffer.concat(chunks).toString('utf8'))
        resolve(value !== null && typeof value === 'object' ? value : {})
      } catch {
        reject(new Error('request body is not JSON'))
      }
    })
    request.on('error', reject)
  })
}

function sendJson(response, status, value) {
  const body = Buffer.from(JSON.stringify(value))
  response.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': body.length,
    'cache-control': 'no-store',
  })
  response.end(body)
}

function captureArgs(mode, rect) {
  if (mode === 'rect' && Array.isArray(rect) && rect.length === 4 && rect.every((value) => Number.isFinite(value))) {
    return ['-x', '-R', rect.join(','), '-t', 'png']
  }
  // -i is the interactive picker (region or space-selected window). No -x:
  // the shutter sound is the platform's answer to "a screenshot was taken".
  // No -c: the clipboard belongs to the reader.
  return ['-i', '-t', 'png']
}

/**
 * Ask the platform tool for one capture.
 * @param {string[]} args - screencapture arguments, without the output path.
 * @param {string} file - PNG destination.
 * @param {AbortSignal} signal - cancels the child when the request goes away.
 * @returns {Promise<{bytes?: Buffer, said?: string, status?: number|null}>}
 */
function take(args, file, signal) {
  return new Promise((resolve) => {
    const child = spawn(CAPTURE_TOOL, [...args, file], { stdio: ['ignore', 'ignore', 'pipe'] })
    let said = ''
    child.stderr.on('data', (chunk) => {
      said += chunk.toString('utf8')
      if (said.length > 8192) said = said.slice(-8192)
    })
    const abort = () => child.kill('SIGTERM')
    signal.addEventListener('abort', abort, { once: true })
    child.on('error', (error) => {
      signal.removeEventListener('abort', abort)
      resolve({ said: said || error.message, status: -1 })
    })
    child.on('close', (status) => {
      signal.removeEventListener('abort', abort)
      resolve({ said, status })
    })
  })
}

/** Run one AppleScript snippet; true when osascript exits 0. */
function osascript(script) {
  return new Promise((resolve) => {
    const child = spawn('/usr/bin/osascript', ['-e', script], { stdio: ['ignore', 'ignore', 'pipe'] })
    let said = ''
    child.stderr.on('data', (chunk) => {
      said += chunk.toString('utf8')
    })
    child.on('error', () => resolve(false))
    child.on('close', (status) => resolve(status === 0))
  })
}

/**
 * Hide this application's windows for one capture, so the screenshot cannot
 * contain the conversation the reader is looking at.
 *
 * The Host half is not the Electron main process (it runs the profile in a
 * utility process), so it cannot call BrowserWindow.hide(). Hiding through
 * System Events is the same affordance as Command-H: the app's windows leave
 * the screen while the system picker stays up, and the windows come back
 * afterwards. A browser-hosted Host has nothing to hide: the Client only asks
 * for this in the Desktop shell.
 * @returns an async restore function, or null when hiding is unavailable.
 */
async function hideWindows() {
  if (process.platform !== 'darwin') return null
  // Only the Desktop Client asks for this; a browser-hosted page sends
  // hideSelf:false, and the local JSON-only route is not a cross-site target.
  const hidden = await osascript('tell application "System Events" to tell process "DeepSeek Harness" to set visible to false')
  if (!hidden) return null
  // Give the compositor one frame to paint the desktop before the picker opens.
  await new Promise((resolve) => setTimeout(resolve, 220))
  return async () => {
    await osascript('tell application "System Events" to tell process "DeepSeek Harness" to set visible to true')
    await osascript('tell application "DeepSeek Harness" to activate')
  }
}

async function capture(request, response, signal) {
  let body
  try {
    body = await readJson(request)
  } catch (error) {
    return sendJson(response, 400, { ok: false, reason: 'failed', message: String(error.message) })
  }
  const mode = body.mode === 'rect' ? 'rect' : 'interactive'
  const file = join(tmpdir(), 'dsh-composer-capture-' + randomUUID() + '.png')
  const restoreWindows = body.hideSelf === true ? await hideWindows() : null
  let result
  try {
    result = await take(captureArgs(mode, body.rect), file, signal)
  } finally {
    if (restoreWindows !== null) await restoreWindows()
  }
  let bytes
  try {
    bytes = await readFile(file)
  } catch {}
  try {
    await unlink(file)
  } catch {}
  if (bytes !== undefined && bytes.length > 0) {
    const size = pngSize(bytes) ?? { width: 0, height: 0 }
    const id = randomUUID()
    pruneImages()
    // Bound what four screenshots can leave behind: the overlay needs the
    // latest capture, not every capture this session ever took.
    while (images.size >= 8) images.delete(images.keys().next().value)
    images.set(id, { bytes, expires: Date.now() + IMAGE_TTL_MS })
    return sendJson(response, 200, { ok: true, url: IMAGE_ROUTE + id + '.png', width: size.width, height: size.height })
  }
  const said = (result.said ?? '').trim()
  // The picker answers a cancel with exit 0 and no picture, sometimes with a
  // warning on stderr; a refusal also exits non-zero. Status decides first,
  // text only explains a failure.
  if (result.status === 0) return sendJson(response, 409, { ok: false, reason: 'cancelled' })
  if (result.status === -1 && said.includes('ENOENT')) {
    return sendJson(response, 501, { ok: false, reason: 'unsupported', message: said })
  }
  const permission = /could not create image|not authorized|permission/i.test(said)
  return sendJson(response, permission ? 403 : 502, {
    ok: false,
    reason: permission ? 'permission' : 'failed',
    message: said || 'screencapture produced no image',
  })
}

async function openSettings(response) {
  if (process.platform !== 'darwin') return sendJson(response, 501, { ok: false, reason: 'unsupported' })
  const url = 'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture'
  await new Promise((resolve) => {
    const child = spawn('/usr/bin/open', [url], { stdio: 'ignore' })
    child.on('error', resolve)
    child.on('close', resolve)
  })
  return sendJson(response, 200, { ok: true })
}

function respondImage(request, response, url) {
  pruneImages()
  const id = url.pathname.slice(IMAGE_ROUTE.length).replace(/\.png$/, '')
  const image = images.get(id)
  if (image === undefined) return sendJson(response, 404, { ok: false, reason: 'gone' })
  response.writeHead(200, {
    'content-type': 'image/png',
    'content-length': image.bytes.length,
    'cache-control': 'no-store',
  })
  response.end(request.method === 'HEAD' ? undefined : image.bytes)
}

async function handleRoute(request, response) {
  const url = new URL(request.url ?? ROUTE, 'http://localhost')
  if (url.pathname.startsWith(IMAGE_ROUTE)) {
    if (request.method !== 'GET' && request.method !== 'HEAD') return sendJson(response, 405, { ok: false })
    return respondImage(request, response, url)
  }
  if (request.method !== 'POST') return sendJson(response, 405, { ok: false })
  if (!(request.headers['content-type'] ?? '').toLowerCase().startsWith('application/json')) {
    return sendJson(response, 415, { ok: false, reason: 'content-type' })
  }
  const controller = new AbortController()
  response.on('close', () => controller.abort())
  if (url.pathname === ROUTE + '/health') return sendJson(response, 200, { ok: true, platform: process.platform })
  if (url.pathname === ROUTE + '/screenshot') {
    if (process.platform !== 'darwin') return sendJson(response, 501, { ok: false, reason: 'unsupported' })
    return capture(request, response, controller.signal).catch((error) =>
      sendJson(response, 500, { ok: false, reason: 'failed', message: String(error?.message ?? error) })
    )
  }
  if (url.pathname === ROUTE + '/open-settings') {
    return openSettings(response).catch(() => sendJson(response, 500, { ok: false }))
  }
  return sendJson(response, 404, { ok: false })
}

export function apply(ctx) {
  ctx.inject(['webServer'], (webCtx) => {
    webCtx.effect(
      () =>
        webCtx.webServer.register({
          kind: 'prefix',
          path: ROUTE,
          handler: handleRoute,
        }),
      'composer-capture: capture routes'
    )
  })
}
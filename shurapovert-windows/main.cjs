const { app, BrowserWindow, Menu, dialog, ipcMain, protocol, session } = require('electron')
const { execFile, spawn } = require('node:child_process')
const { randomUUID } = require('node:crypto')
const { createReadStream, constants: fsConstants } = require('node:fs')
const fs = require('node:fs/promises')
const path = require('node:path')
const { Readable } = require('node:stream')
const { promisify } = require('node:util')
const { createModelPack } = require('./model-pack.cjs')
const execFileAsync = promisify(execFile)

const scheme = 'shurapov'
const origin = `${scheme}://app`
const pageURL = `${origin}/index.html`
const rendererRoot = path.join(__dirname, 'renderer')
const maximumBytes = 350_000_000
const chunkSize = 8 * 1024 * 1024
const cancellation = 'SHURUP_CANCELLED'
const vulkanSetupFailure = /vk(?:Create(?:Instance|Device)|Enumerate(?:PhysicalDevices|Instance(?:ExtensionProperties|Version))) failed (-\d+)\b/
const unavailableVulkanResults = new Set(['-3', '-6', '-7', '-8', '-9'])
const pngSignature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10])
const models = new Map([
  ['photo', 'realesrgan-x4plus'],
  ['illustration', 'realesrgan-x4plus-anime'],
])
const extensions = new Map([['png', 'png'], ['jpeg', 'jpg'], ['tiff', 'tiff']])
const mime = new Map([
  ['.html', 'text/html; charset=utf-8'], ['.css', 'text/css; charset=utf-8'],
  ['.js', 'text/javascript; charset=utf-8'], ['.mjs', 'text/javascript; charset=utf-8'],
  ['.jpg', 'image/jpeg'], ['.jpeg', 'image/jpeg'], ['.png', 'image/png'],
  ['.webp', 'image/webp'], ['.svg', 'image/svg+xml'], ['.avif', 'image/avif'],
  ['.woff', 'font/woff'], ['.woff2', 'font/woff2'], ['.ttf', 'font/ttf'],
])
const securityHeaders = {
  'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; font-src 'self'; connect-src 'self' blob: data:; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
  'X-Content-Type-Options': 'nosniff',
  'Cache-Control': 'no-store',
}

let window
let job
let pendingSave
let quitting = false
let quitCleanup
let cpuJobID
let cpuArchitecture
let modelImport
const downloads = new Map()

app.setName('Шураповерт')
if (process.platform === 'win32') {
  const profile = app.commandLine.getSwitchValue('user-data-dir')
  app.setPath('userData', profile ? path.resolve(profile) : path.join(app.getPath('appData'), 'Shurapovert Public'))
}
const modelPack = process.platform === 'win32' ? createModelPack({
  dataDirectory: app.getPath('userData'),
  vulkanLoaderPath: path.join(path.dirname(process.execPath), 'vulkan-1.dll'),
}) : null
app.commandLine.appendSwitch('disable-background-networking')
protocol.registerSchemesAsPrivileged([{
  scheme,
  privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true },
}])

function requireWindow(event) {
  if (!window || window.isDestroyed() || event.sender !== window.webContents ||
      event.senderFrame !== window.webContents.mainFrame || event.senderFrame.url !== pageURL) {
    throw new Error('Запрос отклонён.')
  }
  return window
}

function staging(name) {
  return fs.mkdtemp(path.join(app.getPath('temp'), `shurapov-${name}-`))
}

function deleteStage(directory) {
  return fs.rm(directory, { recursive: true, force: true, maxRetries: 3 })
}

async function closeDownload(transfer) {
  downloads.delete(transfer.token)
  if (transfer.stream && !transfer.stream.closed) {
    // Windows retains the output until the stream's file handle closes.
    const closed = new Promise(resolve => transfer.stream.once('close', resolve))
    transfer.stream.destroy()
    await closed
  }
  if (transfer.directory) await deleteStage(transfer.directory)
}

function publishDownload(filePath, size, metadata = {}) {
  const token = randomUUID()
  downloads.set(token, { token, filePath, size, ...metadata })
  return { token, size }
}

async function serveRenderer(request) {
  const url = new URL(request.url)
  const missing = () => new Response(null, { status: 404 })
  if (request.method !== 'GET' || url.host !== 'app') return missing()

  const download = /^\/_download\/([a-f0-9-]{36})$/.exec(url.pathname)
  if (download) {
    const transfer = downloads.get(download[1])
    if (!transfer || transfer.stream) return missing()
    const stream = createReadStream(transfer.filePath, { end: transfer.size - 1 })
    transfer.stream = stream
    stream.once('close', () => { void closeDownload(transfer).catch(() => {}) })
    return new Response(Readable.toWeb(stream), {
      headers: {
        ...securityHeaders,
        'Content-Type': 'application/octet-stream',
        'Content-Length': String(transfer.size),
      },
    })
  }

  const reference = decodeURIComponent(url.pathname).slice(1)
  const extension = path.extname(reference)
  if (!mime.has(extension) ||
      !/^(?:[a-z0-9_-]+\.(?:html|js|mjs|css)|assets\/[a-z0-9_.\/-]+)$/i.test(reference) ||
      reference.split('/').some(part => !part || part === '.' || part === '..')) return missing()

  try {
    const bytes = await fs.readFile(path.join(rendererRoot, reference))
    return new Response(bytes, {
      headers: { ...securityHeaders, 'Content-Type': mime.get(extension) },
    })
  } catch {
    return missing()
  }
}

async function chooseImage(event) {
  const parent = requireWindow(event)
  const choice = await dialog.showOpenDialog(parent, {
    title: 'Открыть фотографию',
    buttonLabel: 'Открыть',
    properties: ['openFile'],
    filters: [
      { name: 'Изображения', extensions: ['jpg', 'jpeg', 'png', 'webp', 'avif', 'gif', 'bmp'] },
      { name: 'Все файлы', extensions: ['*'] },
    ],
  })
  if (choice.canceled || parent.isDestroyed()) return null

  const filePath = choice.filePaths[0]
  const info = await fs.stat(filePath)
  if (!info.isFile() || info.size < 1 || info.size > maximumBytes) {
    throw new Error('Выберите изображение размером до 350 МБ.')
  }
  return { name: path.basename(filePath), ...publishDownload(filePath, info.size) }
}

async function chooseModelArchive(event) {
  const parent = requireWindow(event)
  if (!modelPack) return true
  if (job || modelImport) throw new Error('Дождись завершения текущей операции.')
  const active = { abort: new AbortController() }
  modelImport = active
  try {
    const choice = await dialog.showOpenDialog(parent, {
      title: 'Выбрать официальный ZIP Real-ESRGAN для Windows',
      buttonLabel: 'Подключить',
      properties: ['openFile'],
      filters: [{ name: 'Архив Real-ESRGAN', extensions: ['zip'] }],
    })
    if (choice.canceled || parent.isDestroyed()) return false
    active.completed = modelPack.prepare({ archive: choice.filePaths[0], signal: active.abort.signal })
    await active.completed
    return true
  } finally {
    modelImport = null
  }
}

function pngSize(input) {
  if (input.length < 33 || !input.subarray(0, 8).equals(pngSignature) ||
      input.toString('ascii', 12, 16) !== 'IHDR') {
    throw new Error('Не удалось прочитать изображение в PNG.')
  }
  return [input.readUInt32BE(16), input.readUInt32BE(20)]
}

function notifyProgress(active, value, backend) {
  if (!active.cancelled && window && !window.isDestroyed()) {
    window.webContents.send('shurapov:progress', { id: active.id, value, backend })
  }
}

function runEngine(active, executable, directory, args, backend) {
  return new Promise((resolve, reject) => {
    const child = spawn(executable, args, {
      cwd: directory, shell: false, windowsHide: true, stdio: ['ignore', 'ignore', 'pipe'],
    })
    active.child = child
    let line = ''
    let failed = false
    let unavailable = false
    let processed = false
    const launchError = 'Не удалось запустить Real-ESRGAN. Проверьте файлы приложения.'
    const runtimeError = backend === 'cpu'
      ? 'Не удалось обработать фото на процессоре. Уменьшите масштаб или выберите «Интерполяция».'
      : 'Real-ESRGAN не завершил обработку. Обновите драйвер видеокарты или выберите «Интерполяция».'

    function parseLine(content) {
      if (/^\d+(?:\.\d+)?%$/.test(content.trim())) {
        processed = true
        notifyProgress(active, Math.min(1, Number.parseFloat(content) / 100), backend)
      } else if (backend === 'gpu' && (/^(?:no vulkan device|invalid gpu device)\b/i.test(content.trim()) ||
          unavailableVulkanResults.has(vulkanSetupFailure.exec(content)?.[1]))) {
        unavailable = true
      } else if (/ failed|out of memory/i.test(content)) {
        failed = true
      }
    }

    child.stderr.setEncoding('utf8')
    child.stderr.on('data', data => {
      const lines = (line + data).split(/\r?\n/)
      line = lines.pop()
      for (const content of lines) parseLine(content)
    })
    child.once('error', () => {
      reject(new Error(active.cancelled ? cancellation : launchError))
    })
    child.once('close', code => {
      active.child = null
      if (line) parseLine(line)
      if (active.cancelled) reject(new Error(cancellation))
      else if (code !== 0 || failed || unavailable) {
        const error = new Error(runtimeError)
        error.vulkanUnavailable = unavailable && !failed && !processed
        reject(error)
      } else resolve()
    })
  })
}

async function resolveCpuEngine(directory) {
  if (!cpuArchitecture) {
    const probe = path.join(directory, 'ncnn-cpu-x64.exe')
    try {
      const { stdout } = await execFileAsync(probe, ['--native-arch'], { windowsHide: true, timeout: 10_000 })
      const architecture = stdout.trim()
      if (architecture !== 'arm64' && architecture !== 'x64') throw new Error('Unsupported CPU')
      cpuArchitecture = architecture
    } catch {
      throw new Error('Не удалось запустить Real-ESRGAN на процессоре. Проверьте файлы приложения.')
    }
  }
  return path.join(directory, `ncnn-cpu-${cpuArchitecture}.exe`)
}

async function runAIEngine(active, executable, cpuDirectory, directory, modelName, output) {
  if (!cpuDirectory || cpuJobID !== active.id) {
    const gpuArgs = [
      '-i', 'input.png', '-o', 'output.png', '-n', modelName, '-m', 'models',
      '-s', '4', '-j', '1:1:1', '-f', 'png',
    ]
    try {
      await runEngine(active, executable, directory, gpuArgs, 'gpu')
      return
    } catch (error) {
      if (!cpuDirectory || !error.vulkanUnavailable || active.cancelled) throw error
      await fs.rm(output, { force: true })
    }
  }
  if (active.cancelled) throw new Error(cancellation)
  notifyProgress(active, 0, 'cpu')
  const cpuExecutable = await resolveCpuEngine(cpuDirectory)
  if (active.cancelled) throw new Error(cancellation)
  await runEngine(active, cpuExecutable, directory, ['input.png', 'output.png', 'models', modelName], 'cpu')
  cpuJobID = active.id
}

async function renderAI(active, input, modelName, width, height) {
  const resourcePath = !app.isPackaged && process.env.SHURUP_REALESRGAN_RESOURCES
    ? path.resolve(process.env.SHURUP_REALESRGAN_RESOURCES)
    : path.join(process.resourcesPath, 'RealESRGAN')
  const suffix = process.platform === 'win32' ? '.exe' : ''
  const runtime = modelPack ? await modelPack.prepare({
    signal: active.abort.signal,
    notify: (stage, value) => notifyProgress(active, value, stage === 'download' ? 'models-download' : 'models-verify'),
  }) : resourcePath
  const executable = path.join(runtime, `realesrgan-ncnn-vulkan${suffix}`)
  const cpuDirectory = suffix ? path.join(resourcePath, 'cpu') : null
  const modelFiles = ['param', 'bin'].map(ext => `${modelName}.${ext}`)
  try {
    await fs.access(executable, fsConstants.X_OK)
    await Promise.all(modelFiles.map(file => fs.access(path.join(runtime, 'models', file))))
  } catch {
    throw new Error('Файлы Real-ESRGAN не найдены. Распакуйте приложение целиком.')
  }

  const directory = await staging('ai')
  let transferred = false
  try {
    // Short ASCII paths work with the Windows runtime's fixed-size model buffers.
    const modelsDirectory = path.join(directory, 'models')
    await fs.mkdir(modelsDirectory)
    await Promise.all([
      fs.writeFile(path.join(directory, 'input.png'), input),
      ...modelFiles.map(file => fs.copyFile(
        path.join(runtime, 'models', file), path.join(modelsDirectory, file)
      )),
    ])
    if (active.cancelled) throw new Error(cancellation)
    notifyProgress(active, 0)
    const output = path.join(directory, 'output.png')
    await runAIEngine(active, executable, cpuDirectory, directory, modelName, output)
    if (active.cancelled) throw new Error(cancellation)

    const result = await fs.open(output, 'r').catch(() => null)
    if (!result) throw new Error('Real-ESRGAN не сформировал изображение.')
    let size
    try {
      const header = Buffer.alloc(33)
      const { bytesRead } = await result.read(header)
      const [outWidth, outHeight] = pngSize(header.subarray(0, bytesRead))
      const info = await result.stat()
      size = info.size
      if (outWidth !== width * 4 || outHeight !== height * 4 || size > maximumBytes) {
        throw new Error('Размер изображения на выходе Real-ESRGAN не совпал с ожидаемым.')
      }
    } finally {
      await result.close()
    }
    if (active.cancelled) throw new Error(cancellation)
    notifyProgress(active, 1)
    transferred = true
    return publishDownload(output, size, { directory, jobID: active.id })
  } finally {
    if (!transferred) await deleteStage(directory)
  }
}

async function startAI(event, request) {
  requireWindow(event)
  const { id, input, model } = request ?? {}
  if (typeof id !== 'string' || !/^[a-zA-Z0-9_-]{1,64}$/.test(id) ||
      !(input instanceof Uint8Array) || input.byteLength > 32_000_000 || !models.has(model)) {
    throw new Error('Параметры обработки недействительны.')
  }
  if (job || modelImport) throw new Error('Дождись завершения текущей операции.')
  const bytes = Buffer.from(input.buffer, input.byteOffset, input.byteLength)
  const [width, height] = pngSize(bytes)
  if (!width || !height || width > 4096 || height > 4096 || width * height > 5_000_000) {
    throw new Error('Изображение слишком большое для Real-ESRGAN. Уменьшите масштаб.')
  }

  const active = { id, child: null, cancelled: false, completed: null, abort: new AbortController() }
  job = active
  try {
    active.completed = renderAI(active, bytes, models.get(model), width, height)
    return await active.completed
  } catch (error) {
    if (active.cancelled) return { cancelled: true }
    throw error
  } finally {
    job = null
  }
}

function cancelJob(active) {
  if (!active) return
  active.cancelled = true
  active.abort.abort()
  active.child?.kill()
}

async function cancelAI(event, id) {
  requireWindow(event)
  if (job?.id === id) cancelJob(job)
  await Promise.all([...downloads.values()]
    .filter(transfer => transfer.jobID !== undefined && transfer.jobID === id)
    .map(closeDownload))
}

function sanitizeFilename(name, extension) {
  const cleaned = name
    .replace(/[<>:"/\\|?*\u0000-\u001f]/g, '_')
    .replace(/\.(?:png|jpe?g|tiff?)$/i, '')
    .slice(0, 210)
    .trim()
    .replace(/[. ]+$/, '')
  const stem = /^(?:con|prn|aux|nul|(?:com|lpt)[0-9¹²³])(?:\.|$)/i.test(cleaned)
    ? `_${cleaned}` : cleaned
  return `${stem || 'Изображение'}.${extension}`
}

async function beginSave(event, request) {
  const parent = requireWindow(event)
  const { suggestedName, format, size } = request ?? {}
  if (typeof suggestedName !== 'string' || suggestedName.length > 2048 ||
      !extensions.has(format) || !Number.isSafeInteger(size) || size < 8 || size > maximumBytes) {
    throw new Error('Не удалось подготовить файл для сохранения.')
  }
  if (pendingSave) throw new Error('Дождитесь завершения сохранения.')

  const upload = { token: randomUUID(), size, format, offset: 0, file: null, writing: null }
  pendingSave = upload
  try {
    const extension = extensions.get(format)
    const choice = await dialog.showSaveDialog(parent, {
      title: 'Сохранить результат',
      buttonLabel: 'Сохранить',
      defaultPath: path.join(app.getPath('pictures'), sanitizeFilename(suggestedName, extension)),
      filters: [{ name: format.toUpperCase(), extensions: format === 'jpeg' ? ['jpg', 'jpeg'] : [extension] }],
    })
    if (choice.canceled || pendingSave !== upload || parent.isDestroyed()) {
      if (pendingSave === upload) pendingSave = null
      return null
    }

    upload.destination = choice.filePath
    upload.stagePath = path.join(path.dirname(upload.destination), `.shurapov-${upload.token}.tmp`)
    upload.file = await fs.open(upload.stagePath, 'wx', 0o600)
    if (pendingSave !== upload || parent.isDestroyed()) {
      await discardSave(upload)
      return null
    }
    return upload.token
  } catch {
    await discardSave(upload)
    throw new Error('Не удалось подготовить файл для сохранения. Выберите другую папку.')
  }
}

function requireSave(event, token) {
  requireWindow(event)
  const upload = pendingSave
  if (!upload?.file || upload.token !== token) throw new Error('Сохранение прервано.')
  return upload
}

function hasFormat(bytes, format) {
  if (format === 'png') return bytes.subarray(0, 8).equals(pngSignature)
  if (format === 'jpeg') return bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff
  const magic = bytes.toString('hex', 0, 4)
  return magic === '49492a00' || magic === '4d4d002a'
}

async function writeSave(event, token, offset, input) {
  const upload = requireSave(event, token)
  if (upload.writing || offset !== upload.offset || !(input instanceof Uint8Array) ||
      input.byteLength !== Math.min(chunkSize, upload.size - offset)) throw new Error('Данные сохранения повреждены.')

  const bytes = Buffer.from(input.buffer, input.byteOffset, input.byteLength)
  if (offset === 0 && !hasFormat(bytes, upload.format)) throw new Error('Формат изображения не совпадает с выбранным.')
  try {
    upload.writing = upload.file.writeFile(bytes)
    await upload.writing
    upload.offset += input.byteLength
  } finally {
    upload.writing = null
  }
}

async function finishSave(event, token) {
  const upload = requireSave(event, token)
  if (upload.offset !== upload.size || upload.writing) throw new Error('Данные сохранения получены не полностью.')
  try {
    await upload.file.close()
    upload.file = null
    await fs.rename(upload.stagePath, upload.destination)
    pendingSave = null
    return { name: path.basename(upload.destination) }
  } catch {
    await discardSave(upload)
    throw new Error('Не удалось сохранить изображение. Выберите другое имя или папку.')
  }
}

async function discardSave(upload) {
  if (!upload) return
  if (pendingSave === upload) pendingSave = null
  await upload.writing?.catch(() => {})
  await upload.file?.close().catch(() => {})
  if (upload.stagePath) await fs.rm(upload.stagePath, { force: true })
}

function createWindow(windowSession) {
  window = new BrowserWindow({
    title: 'Шураповерт',
    icon: path.join(rendererRoot, 'assets', 'icon.png'),
    width: 1380,
    height: 900,
    minWidth: 840,
    minHeight: 620,
    backgroundColor: '#181a17',
    show: false,
    webPreferences: {
      session: windowSession,
      preload: path.join(__dirname, 'preload.cjs'),
      sandbox: true,
      contextIsolation: true,
      nodeIntegration: false,
      webviewTag: false,
    },
  })
  const main = window
  main.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  main.webContents.on('will-navigate', event => event.preventDefault())
  main.webContents.on('will-frame-navigate', event => event.preventDefault())
  main.webContents.on('will-attach-webview', event => event.preventDefault())
  main.once('ready-to-show', () => main.show())
  main.once('closed', () => {
    window = null
    cancelJob(job)
    modelImport?.abort.abort()
    quitCleanup = Promise.allSettled([
      job?.completed,
      modelImport?.completed,
      discardSave(pendingSave),
      ...[...downloads.values()].map(closeDownload),
    ])
  })
  void main.loadURL(pageURL)
}

ipcMain.handle('shurapov:choose', chooseImage)
ipcMain.handle('shurapov:model-archive', chooseModelArchive)
ipcMain.handle('shurapov:models-ready', event => {
  requireWindow(event)
  return modelPack ? modelPack.ready() : true
})
ipcMain.handle('shurapov:ai', startAI)
ipcMain.handle('shurapov:cancel', cancelAI)
ipcMain.handle('shurapov:save-start', beginSave)
ipcMain.handle('shurapov:save-write', writeSave)
ipcMain.handle('shurapov:save-finish', finishSave)
ipcMain.handle('shurapov:save-abort', (event, token) => discardSave(requireSave(event, token)))

void app.whenReady().then(() => {
  Menu.setApplicationMenu(null)
  const windowSession = session.fromPartition('shurapov')
  windowSession.setPermissionRequestHandler((_contents, _permission, callback) => callback(false))
  windowSession.setPermissionCheckHandler(() => false)
  windowSession.on('will-download', event => event.preventDefault())
  windowSession.webRequest.onBeforeRequest((details, callback) => {
    callback({ cancel: !details.url.startsWith(`${origin}/`) && !/^(?:blob:|data:)/.test(details.url) })
  })
  windowSession.protocol.handle(scheme, serveRenderer)
  createWindow(windowSession)
  app.on('activate', () => { if (!window) createWindow(windowSession) })
})

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit()
})
app.on('before-quit', event => {
  if (quitting) return
  event.preventDefault()
  quitting = true
  if (window && !window.isDestroyed()) window.destroy()
  void Promise.resolve(quitCleanup).finally(() => app.quit())
})

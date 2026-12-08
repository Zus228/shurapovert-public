'use strict'

const { createHash } = require('node:crypto')
const { createReadStream } = require('node:fs')
const fs = require('node:fs/promises')
const path = require('node:path')
const { unzipSync } = require('./vendor/fflate.cjs')

const version = '20220424'
const archiveName = `realesrgan-ncnn-vulkan-${version}-windows.zip`
const archiveSize = 45474481
const archiveSha256 = 'abc02804e17982a3be33675e4d471e91ea374e65b70167abc09e31acb412802d'
const upstream = 'https://github.com/xinntao/Real-ESRGAN'
const urls = [
  `${upstream}/releases/download/v0.2.5.0/${archiveName}`,
  'https://api.github.com/repos/xinntao/Real-ESRGAN/releases/assets/63494469',
]
const releaseHosts = new Set([
  'github.com', 'api.github.com', 'release-assets.githubusercontent.com',
  'objects.githubusercontent.com', 'github-releases.githubusercontent.com',
])
const entries = {
  'models/realesrgan-x4plus.param': [116029, '35330ececcea33b6c397a72548e788d5d53becee4734c50b7fada36e89f10a86'],
  'models/realesrgan-x4plus.bin': [33424520, '713ee713b0353afaa27976f0563a64a5043bd70b9bd8936c2e26e25ebcdbcddf'],
  'models/realesrgan-x4plus-anime.param': [30290, '2b8fb6e0ae4d2d85704ca08c119a2f5ea40add4f2ecd512eb7f4cd44b6127ed4'],
  'models/realesrgan-x4plus-anime.bin': [8943500, 'fe01c269cfd10cdef8e018ab66ebe750cf79c7af4d1f9c16c737e1295229bacc'],
  'realesrgan-ncnn-vulkan.exe': [6161408, '07e49f7cbb4ede01ae4dd4c399d3a7e5846e3d2085c3128eff881e55cb7b1a0c'],
  'vcomp140.dll': [182704, '8f72ef2e483465444b2059fc6744d6cb22cd8d8a27f6fa56befd2a42dcd0f78b'],
}
const vulkanName = 'vulkan-1.dll'
const vulkanFile = [957440, 'f8b2913970e91783c2a112ad7815729651379d15dd2822302c7b686cacb2ce6a']
const invalidArchive = 'Нужен оригинальный ZIP Real-ESRGAN 20220424 для Windows. Контрольная сумма не совпала.'
const sizeExceeded = 'Размер скачанного архива Real-ESRGAN отличается от ожидаемого.'
const sha = (data) => createHash('sha256').update(data).digest('hex')

function check(data, [size, checksum]) {
  return data?.byteLength === size && sha(data) === checksum
}

async function validFile(file, [size, expected]) {
  try {
    const info = await fs.lstat(file)
    if (!info.isFile() || info.size !== size) return false
    const hash = createHash('sha256')
    for await (const chunk of createReadStream(file)) hash.update(chunk)
    return hash.digest('hex') === expected
  } catch {
    return false
  }
}

async function openRelease(url, request, signal) {
  for (let redirects = 0; redirects <= 5; redirects += 1) {
    const location = new URL(url)
    if (location.protocol !== 'https:' || location.username || location.password ||
        location.port || !releaseHosts.has(location.hostname)) {
      throw new Error('Адрес источника Real-ESRGAN недействителен.')
    }
    const response = await request(location.href, {
      redirect: 'manual', signal,
      headers: { Accept: 'application/octet-stream', 'User-Agent': 'Shurapovert-Model-Setup' },
    })
    if (response.status < 300 || response.status >= 400) return response
    const redirect = response.headers.get('location')
    await response.body?.cancel()
    if (!redirect) break
    url = new URL(redirect, location).href
  }
  throw new Error('GitHub не выдал адрес архива.')
}

async function readFromGitHub(request, signal, notify) {
  const bytes = Buffer.alloc(archiveSize)
  for (const url of urls) {
    try {
      notify('download', 0)
      const response = await openRelease(url, request, AbortSignal.any([signal, AbortSignal.timeout(480_000)]))
      if (!response.ok || !response.body) {
        await response.body?.cancel()
        continue
      }
      let offset = 0
      for await (const chunk of response.body) {
        signal.throwIfAborted()
        if (offset + chunk.length > bytes.length) throw new Error(sizeExceeded)
        bytes.set(chunk, offset)
        offset += chunk.length
        notify('download', offset / bytes.length)
      }
      if (offset !== bytes.length || !check(bytes, [archiveSize, archiveSha256])) throw new Error(invalidArchive)
      return bytes
    } catch {
      signal.throwIfAborted()
    }
  }
  throw new Error('Не удалось получить проверенный архив у Real-ESRGAN. Повтори загрузку или выбери официальный ZIP.')
}

async function readLocal(archive) {
  const file = await fs.open(archive, 'r')
  try {
    const info = await file.stat()
    if (!info.isFile() || info.size !== archiveSize) throw new Error(invalidArchive)
    const bytes = Buffer.alloc(archiveSize)
    let offset = 0
    while (offset < bytes.length) {
      const { bytesRead } = await file.read(bytes, offset, bytes.length - offset, offset)
      if (!bytesRead) throw new Error(invalidArchive)
      offset += bytesRead
    }
    if (!check(bytes, [archiveSize, archiveSha256])) throw new Error(invalidArchive)
    return bytes
  } finally {
    await file.close()
  }
}

function createModelPack({ dataDirectory, vulkanLoaderPath, request = fetch }) {
  const cache = path.join(dataDirectory, 'ai', `realesrgan-${version}-${archiveSha256.slice(0, 12)}`)
  const expectedFiles = { ...entries, [vulkanName]: vulkanFile }
  let pending
  async function ready() {
    const results = await Promise.all(Object.entries(expectedFiles).map(([entry, signature]) =>
      validFile(path.join(cache, entry), signature)))
    return results.every(Boolean)
  }

  async function install(archive, signal, notify) {
    const input = archive ? await readLocal(archive) : await readFromGitHub(request, signal, notify)
    signal.throwIfAborted()
    notify('verify', 0)

    // Verify the pinned upstream checksum before reading any ZIP entries.
    const files = unzipSync(input, { filter: ({ name, originalSize }) => entries[name]?.[0] === originalSize })
    for (const [entry, signature] of Object.entries(entries)) {
      if (!check(files[entry], signature)) throw new Error(invalidArchive)
    }
    const loader = await fs.readFile(vulkanLoaderPath)
    if (!check(loader, vulkanFile)) throw new Error('Библиотека Vulkan повреждена. Распакуй архив приложения заново.')

    const parent = path.dirname(cache)
    await fs.mkdir(parent, { recursive: true })
    const stage = await fs.mkdtemp(path.join(parent, '.install-'))
    try {
      await fs.mkdir(path.join(stage, 'models'))
      await Promise.all(Object.keys(entries).map(entry => fs.writeFile(path.join(stage, entry), files[entry])))
      await fs.writeFile(path.join(stage, vulkanName), loader)
      signal.throwIfAborted()
      await fs.mkdir(path.join(cache, 'models'), { recursive: true })
      // Replacing a cached file with verified bytes is atomic on the same volume.
      // Every file must validate before a new app process can reuse the full pack.
      for (const entry of Object.keys(expectedFiles)) await fs.rename(path.join(stage, entry), path.join(cache, entry))
      return cache
    } finally {
      await fs.rm(stage, { recursive: true, force: true, maxRetries: 3 })
    }
  }

  function prepare({ archive, signal = new AbortController().signal, notify = () => {} } = {}) {
    if (pending) return pending
    pending = (async () => {
      signal.throwIfAborted()
      if (await ready()) return cache
      return install(archive, signal, notify)
    })().finally(() => { pending = null })
    return pending
  }

  return { ready, prepare }
}

module.exports = { archiveName, archiveSize, archiveSha256, createModelPack }

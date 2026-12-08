const { contextBridge, ipcRenderer } = require('electron')

const saveChunkSize = 8 * 1024 * 1024

async function invoke(channel, ...args) {
  try {
    return await ipcRenderer.invoke(channel, ...args)
  } catch (error) {
    const message = error.message.replace(/^Error invoking remote method '[^']+': Error: /, '')
    throw new Error(message)
  }
}

async function receive(transfer) {
  const response = await fetch(`shurapov://app/_download/${transfer.token}`, { cache: 'no-store' })
  if (!response.ok) throw new Error('Не удалось прочитать изображение.')
  const bytes = new Uint8Array(await response.arrayBuffer())
  if (bytes.byteLength !== transfer.size) throw new Error('Изображение получено не полностью.')
  return bytes
}

contextBridge.exposeInMainWorld('shurapov', {
  modelsReady() {
    return invoke('shurapov:models-ready')
  },

  chooseModelArchive() {
    return invoke('shurapov:model-archive')
  },

  async chooseImage() {
    const transfer = await invoke('shurapov:choose')
    if (!transfer) return null
    return { name: transfer.name, bytes: await receive(transfer) }
  },

  async runAI({ id, input, model }) {
    const transfer = await invoke('shurapov:ai', { id, input, model })
    if (transfer.cancelled) throw new Error('SHURUP_CANCELLED')
    return receive(transfer)
  },

  cancel(id) {
    return invoke('shurapov:cancel', id)
  },

  onProgress(callback) {
    if (typeof callback !== 'function') throw new TypeError('Нужна функция обновления прогресса.')
    const listener = (_event, payload) => callback(payload)
    ipcRenderer.on('shurapov:progress', listener)
    return () => ipcRenderer.removeListener('shurapov:progress', listener)
  },

  async save({ suggestedName, format, bytes }) {
    const token = await invoke('shurapov:save-start', {
      suggestedName, format, size: bytes.byteLength,
    })
    if (!token) return null
    try {
      for (let offset = 0; offset < bytes.byteLength; offset += saveChunkSize) {
        const chunk = bytes.slice(offset, offset + saveChunkSize)
        await invoke('shurapov:save-write', token, offset, chunk)
      }
      return await invoke('shurapov:save-finish', token)
    } catch (error) {
      await invoke('shurapov:save-abort', token).catch(() => {})
      throw error
    }
  },
})

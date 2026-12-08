'use strict';

const api = window.shurapov;
const get = (id) => document.getElementById(id);
const ui = Object.fromEntries([
  'file-input', 'open-button', 'drop-zone', 'canvas', 'image-stage', 'image-original', 'image-result',
  'split-range', 'split-handle', 'mode-compare', 'mode-original', 'mode-result', 'zoom-out',
  'zoom-fit', 'zoom-in', 'file-name', 'source-size', 'target-size', 'model', 'model-help',
  'scale', 'scale-value', 'double-pass', 'denoise', 'denoise-value', 'sharpness', 'sharpness-value',
  'saturation', 'saturation-value', 'format', 'quality', 'quality-value', 'quality-row',
  'reset', 'render', 'save', 'progress-row', 'progress-bar', 'progress-label', 'cancel',
  'status', 'error', 'model-setup', 'model-import',
].map((id) => [id, get(id)]));
const modes = ['compare', 'original', 'result'];
const modelHelp = {
  photo: 'Для фотографий, пейзажей и текстур.',
  illustration: 'Для рисунков, аниме и чётких контуров.',
  lanczos: 'Быстрое увеличение с сохранением исходных деталей.',
};
const formatNames = { png: 'PNG', jpeg: 'JPEG', tiff: 'TIFF' };
const MAX_INPUT_BYTES = 350_000_000;
const MAX_PIXELS = 80_000_000;
const MAX_EDGE = 16_384;
const defaults = { model: 'photo', scale: 2, double: false, denoise: 0, sharpness: 0, saturation: 0 };
const state = {
  original: null, result: null, mode: 'compare', zoom: 1, split: 50,
  job: null, opening: false, saving: false, progress: 0, saved: '', revision: 0,
  modelsReady: null, importingModels: false,
};

function settings() {
  return {
    model: ui.model.value,
    scale: Number(ui.scale.value),
    double: ui['double-pass'].checked,
    denoise: Number(ui.denoise.value),
    sharpness: Number(ui.sharpness.value),
    saturation: Number(ui.saturation.value),
  };
}

function sizeFor(image, config) {
  const factor = config.scale * (config.double ? 2 : 1);
  return { width: image.width * factor, height: image.height * factor, factor };
}

function supportedSize(width, height) {
  return width > 0 && height > 0 && width <= MAX_EDGE && height <= MAX_EDGE && width * height <= MAX_PIXELS;
}

function dimensions(width, height) {
  return `${width.toLocaleString('ru-RU')} × ${height.toLocaleString('ru-RU')}`;
}

function label(button, value) {
  (button.querySelector('.button-label') || button).textContent = value;
}

function setError(text = '') {
  ui.error.textContent = text;
  ui.error.hidden = !text;
}

async function refreshModelStatus() {
  if (!api?.modelsReady) return;
  state.modelsReady = await api.modelsReady().catch(() => false);
  renderControls();
}

function sameSettings(a, b) {
  return a && Object.keys(defaults).every((key) => a[key] === b[key]);
}

function canExport() {
  return state.result && sameSettings(state.result.config, settings()) && !state.job && !state.opening && !state.saving;
}

function renderProgress() {
  const { job, progress } = state;
  if (!job) return;

  const bar = ui['progress-bar'];
  if (job.modelStage && !job.canceled) {
    if (job.modelStage === 'models-download') {
      const percentage = Math.floor(job.modelProgress * 100);
      bar.value = percentage;
      ui['progress-label'].textContent = `Загружаю модели · ${percentage}%`;
    } else {
      bar.removeAttribute('value');
      ui['progress-label'].textContent = 'Проверяю модели…';
    }
    return;
  }
  if (job.progressKnown && !job.canceled) bar.value = progress * 100;
  else bar.removeAttribute('value');

  let caption = job.progressKnown ? 'Обработка' : 'Подготовка изображения';
  if (job.pass) {
    caption = job.backend === 'cpu' ? 'ИИ на процессоре' : 'ИИ';
    if (job.passes > 1) caption += ` · проход ${job.pass} из ${job.passes}`;
    if (!job.progressKnown) caption += ' · подготовка';
  }
  ui['progress-label'].textContent = job.canceled ? 'Отмена…'
    : job.progressKnown ? `${caption} · ${Math.round(progress * 100)}%` : `${caption}…`;
}

function renderControls() {
  const config = settings();
  const { original, result, job, opening, saving } = state;
  const format = ui.format.value;
  const size = original ? sizeFor(original, config) : null;
  const fits = !size || supportedSize(size.width, size.height);
  const stale = result && !sameSettings(result.config, config);

  ui['file-name'].textContent = original ? original.name : 'Откройте или перетащите фото';
  ui['source-size'].textContent = original ? dimensions(original.width, original.height) : '';
  ui['target-size'].textContent = size ? `${dimensions(size.width, size.height)} px` : '—';
  ui['quality-row'].hidden = format !== 'jpeg';
  ui['model-help'].textContent = modelHelp[config.model];
  ui['model-setup'].hidden = state.modelsReady !== false || config.model === 'lanczos' || !!job;
  ui['model-import'].disabled = state.importingModels || opening || saving;
  ui['model-import'].textContent = state.importingModels ? 'Проверяю официальный ZIP…' : 'Выбрать официальный ZIP';

  for (const id of ['scale', 'denoise', 'sharpness', 'saturation', 'quality']) {
    const input = ui[id];
    const value = Number(input.value);
    const symbol = id === 'scale' ? '×' : id === 'quality' ? '%' : '';
    ui[`${id}-value`].textContent = id === 'saturation' && value > 0 ? `+${value}` : `${value}${symbol}`;
    input.style.setProperty('--fill', `${((value - input.min) / (input.max - input.min)) * 100}%`);
    input.setAttribute('aria-valuetext', ui[`${id}-value`].textContent);
  }

  for (const id of ['model', 'scale', 'double-pass', 'denoise', 'sharpness', 'saturation', 'format', 'quality', 'reset']) {
    ui[id].disabled = !!job;
  }
  ui['open-button'].disabled = saving;
  ui.render.disabled = !original || !!job || opening || saving || state.importingModels || !fits;
  ui.render.hidden = !!job;
  ui.save.disabled = !canExport();
  ui['progress-row'].hidden = !job;
  ui.cancel.hidden = !job;
  ui.cancel.disabled = !job || job.canceled;
  renderProgress();
  label(ui.render, stale ? 'Обновить результат' : 'Увеличить фото');
  label(ui.save, saving ? 'Сохранение…' : `Сохранить ${formatNames[format]}`);

  const status = !fits ? 'Максимум 80 Мп и 16 384 px на сторону. Уменьшите масштаб.'
    : opening ? 'Открываю…'
    : state.saved ? `Сохранено · ${state.saved}`
    : stale ? 'Результат нужно обновить'
    : result ? `${dimensions(result.width, result.height)} на выходе`
    : original?.demo ? 'Пример'
    : '';
  ui.status.textContent = status;
  ui.status.dataset.warning = !fits || !!stale ? 'true' : 'false';

  const mode = result ? state.mode : 'original';
  ui['image-stage'].dataset.mode = mode;
  for (const allowed of modes) {
    const button = ui[`mode-${allowed}`];
    button.disabled = !original || (!result && allowed !== 'original');
    button.setAttribute('aria-pressed', String(!!original && mode === allowed));
  }
  ui['zoom-out'].disabled = !original || state.zoom <= 1;
  ui['zoom-in'].disabled = !original || state.zoom >= 4;
  ui['zoom-fit'].disabled = !original;
  ui['zoom-fit'].textContent = state.zoom === 1 ? 'Вписать' : `${Math.round(state.zoom * 100)}%`;
  ui['split-range'].disabled = !original || mode !== 'compare';
  for (const id of ['drop-zone', 'canvas', 'image-stage']) ui[id].dataset.empty = String(!original);
  ui['split-range'].value = state.split;
  ui['image-stage'].style.setProperty('--split', `${state.split}%`);
  ui['image-stage'].style.setProperty('--zoom', state.zoom);
}

function showPhoto(photo) {
  state.original?.dispose?.();
  state.result?.dispose?.();
  state.original = photo;
  state.result = null;
  state.mode = 'compare';
  state.split = 50;
  state.zoom = 1;
  state.saved = '';
  ui['image-original'].src = photo.url;
  ui['image-result'].removeAttribute('src');
  ui['image-stage'].style.setProperty('--photo-ratio', String(photo.width / photo.height));
  renderControls();
}

function showResult(photo) {
  state.result?.dispose?.();
  state.result = photo;
  ui['image-result'].src = photo.url;
  renderControls();
}

function loadImage(url) {
  return new Promise((resolve, reject) => {
    const image = new Image();
    image.onload = () => resolve({ image, url, width: image.naturalWidth, height: image.naturalHeight });
    image.onerror = () => reject(new Error('Не удалось открыть изображение. Выберите JPG, PNG, WebP или BMP.'));
    image.src = url;
  });
}

async function decodeBlob(blob) {
  const url = URL.createObjectURL(blob);
  try {
    return { ...await loadImage(url), blob, dispose: () => URL.revokeObjectURL(url) };
  } catch (error) {
    URL.revokeObjectURL(url);
    throw error;
  }
}

function newCanvas(width, height) {
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  return canvas;
}

function draw(source, width, height) {
  const canvas = newCanvas(width, height);
  const context = canvas.getContext('2d', { willReadFrequently: true });
  context.imageSmoothingQuality = 'high';
  context.drawImage(source, 0, 0, width, height);
  return canvas;
}

function toBlob(canvas, type = 'image/png', quality) {
  return new Promise((resolve, reject) => {
    canvas.toBlob((blob) => blob ? resolve(blob) : reject(new Error('Не удалось закодировать результат.')), type, quality);
  });
}

function release(canvas) {
  canvas.width = 1;
  canvas.height = 1;
}

function checkpoint(job) {
  if (job.canceled || state.job !== job) throw new DOMException('Отменено', 'AbortError');
}

function setProgress(job, value) {
  if (state.job !== job || job.canceled) return;
  state.progress = Math.max(state.progress, Math.min(1, value));
  renderProgress();
}

function pause() {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

async function processDetails(canvas, { denoise = 0, sharpness = 0, saturation = 0 }, job) {
  if (!denoise && !sharpness && !saturation) return;
  const { width, height } = canvas;
  const context = canvas.getContext('2d');
  const stride = width * 4;
  const strength = denoise / 150;
  const threshold = 8 + denoise * 0.48;
  const sharpAmount = sharpness / 85;
  const saturationAmount = 1 + saturation / 100;
  const linesPerStrip = Math.max(2, Math.min(160, Math.floor(800_000 / width)));
  let previous = null;

  for (let y = 0; y < height; y += linesPerStrip) {
    checkpoint(job);
    const count = Math.min(linesPerStrip, height - y);
    const first = Math.max(0, y - 1);
    const readCount = Math.min(height - first, count + y - first + 1);
    const source = context.getImageData(0, first, width, readCount).data;
    if (previous) source.set(previous);
    previous = source.slice((y - first + count - 1) * stride, (y - first + count) * stride);
    const target = context.createImageData(width, count);
    const dst = target.data;

    for (let row = 0; row < count; row += 1) {
      const line = row + y - first;
      const top = Math.max(0, line - 1) * stride;
      const center = line * stride;
      const bottom = Math.min(readCount - 1, line + 1) * stride;
      for (let x = 0; x < width; x += 1) {
        const col = x * 4;
        const pixel = center + col;
        const out = row * stride + col;
        const alpha = source[pixel + 3];
        dst[out + 3] = alpha;
        if (!alpha) continue;

        let r = source[pixel];
        let g = source[pixel + 1];
        let b = source[pixel + 2];
        if (denoise || sharpness) {
          const left = center + Math.max(0, col - 4);
          const right = center + Math.min(stride - 4, col + 4);
          const above = top + col;
          const below = bottom + col;
          const a = source[left + 3] === alpha ? left : pixel;
          const b1 = source[right + 3] === alpha ? right : pixel;
          const c = source[above + 3] === alpha ? above : pixel;
          const d = source[below + 3] === alpha ? below : pixel;
          const dr = r - (source[a] + source[b1] + source[c] + source[d]) / 4;
          const dg = g - (source[a + 1] + source[b1 + 1] + source[c + 1] + source[d + 1]) / 4;
          const db = b - (source[a + 2] + source[b1 + 2] + source[c + 2] + source[d + 2]) / 4;
          const difference = Math.max(Math.abs(dr), Math.abs(dg), Math.abs(db));
          const amount = sharpAmount - strength * Math.max(0, 1 - difference / threshold);
          r += dr * amount;
          g += dg * amount;
          b += db * amount;
        }
        if (saturation) {
          const luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
          r = luma + (r - luma) * saturationAmount;
          g = luma + (g - luma) * saturationAmount;
          b = luma + (b - luma) * saturationAmount;
        }
        dst[out] = r;
        dst[out + 1] = g;
        dst[out + 2] = b;
      }
    }
    context.putImageData(target, 0, y);
    await pause();
  }
}

function aiSize(width, height) {
  const fit = Math.min(1, MAX_EDGE / (4 * Math.max(width, height)), Math.sqrt(MAX_PIXELS / (16 * width * height)));
  return { width: Math.max(1, Math.floor(width * fit)), height: Math.max(1, Math.floor(height * fit)) };
}

async function aiPass(image, width, height, config, job, denoise = 0) {
  job.pass += 1;
  job.progressKnown = false;
  job.backend = null;
  setProgress(job, job.start);

  const size = aiSize(width, height);
  const canvas = draw(image, size.width, size.height);
  let input;
  try {
    await processDetails(canvas, { denoise }, job);
    input = new Uint8Array(await (await toBlob(canvas)).arrayBuffer());
  } finally {
    release(canvas);
  }
  checkpoint(job);
  const bytes = await api.runAI({ id: job.id, input, model: config.model });
  checkpoint(job);
  return decodeBlob(new Blob([bytes], { type: 'image/png' }));
}

async function upscale() {
  if (ui.render.disabled || !state.original) return;
  const config = settings();
  const original = state.original;
  const { width, height } = sizeFor(original, config);
  const job = {
    id: crypto.randomUUID(), start: 0.06, length: config.double ? 0.42 : 0.75,
    pass: 0, passes: config.double ? 2 : 1, progressKnown: false, backend: null, canceled: false,
  };
  state.job = job;
  state.progress = 0;
  state.saved = '';
  setError();
  renderControls();

  let sourceCanvas;
  let output;
  let first;
  let second;
  try {
    await pause();
    if (config.model === 'lanczos') {
      sourceCanvas = draw(original.image, original.width, original.height);
      await processDetails(sourceCanvas, { denoise: config.denoise }, job);
      if (config.double) {
        const resized = draw(sourceCanvas, original.width * config.scale, original.height * config.scale);
        release(sourceCanvas);
        sourceCanvas = resized;
      }
      output = draw(sourceCanvas, width, height);
    } else {
      if (!api) throw new Error('Откройте «Шураповерт», чтобы запустить AI-модель.');
      first = await aiPass(original.image, original.width, original.height, config, job, config.denoise);
      if (config.double) {
        job.start = 0.51;
        job.length = 0.33;
        second = await aiPass(first.image, Math.ceil(width / 4), Math.ceil(height / 4), config, job);
      }
      output = draw((second || first).image, width, height);
    }
    checkpoint(job);
    job.pass = 0;
    job.progressKnown = true;
    setProgress(job, 0.87);
    await processDetails(output, { sharpness: config.sharpness, saturation: config.saturation }, job);
    const processed = await decodeBlob(await toBlob(output));
    if (job.canceled) {
      processed.dispose();
      checkpoint(job);
    }
    if (state.mode === 'original') state.mode = 'compare';
    showResult({ ...processed, config });
    setProgress(job, 1);
  } catch (error) {
    if (!job.canceled) setError(error.message || 'Ошибка обработки. Попробуйте меньший масштаб.');
  } finally {
    first?.dispose();
    second?.dispose();
    if (sourceCanvas) release(sourceCanvas);
    if (output) release(output);
    if (state.job === job) state.job = null;
    renderControls();
    if (config.model !== 'lanczos') void refreshModelStatus();
  }
}

function cancel() {
  const { job } = state;
  if (!job || job.canceled) return;
  job.canceled = true;
  api?.cancel(job.id).catch(() => {});
  renderControls();
}

async function openBytes(name, bytes, revision) {
  const photo = await decodeBlob(new Blob([bytes]));
  if (revision !== state.revision) {
    photo.dispose();
    return;
  }
  showPhoto({ ...photo, name });
}

async function openPhoto(file) {
  if (state.saving) return;
  if (file && (!Number.isSafeInteger(file.size) || file.size < 1 || file.size > MAX_INPUT_BYTES)) {
    setError('Выберите изображение размером до 350 МБ.');
    return;
  }
  cancel();
  const revision = ++state.revision;
  state.opening = true;
  setError();
  renderControls();
  try {
    const data = file
      ? { name: file.name, bytes: new Uint8Array(await file.arrayBuffer()) }
      : await api.chooseImage();
    if (data) await openBytes(data.name, data.bytes, revision);
  } catch (error) {
    if (revision === state.revision) setError(error.message || 'Не удалось открыть файл.');
  } finally {
    if (revision === state.revision) {
      state.opening = false;
      renderControls();
    }
  }
}

function createTiff(canvas) {
  const { width, height } = canvas;
  const samples = 4;
  const rowsPerStrip = Math.min(height, 128);
  const stripCount = Math.ceil(height / rowsPerStrip);
  const entries = 13;
  const bitsOffset = 8 + 2 + (entries * 12) + 4;
  const offsetsAt = bitsOffset + 8;
  const countsAt = offsetsAt + (stripCount > 1 ? stripCount * 4 : 0);
  const pixelsAt = countsAt + (stripCount > 1 ? stripCount * 4 : 0);
  const header = new ArrayBuffer(pixelsAt);
  const view = new DataView(header);
  const short = (offset, value) => view.setUint16(offset, value, true);
  const long = (offset, value) => view.setUint32(offset, value, true);
  short(0, 0x4949);
  short(2, 42);
  long(4, 8);
  short(8, entries);
  let cursor = 10;
  function tag(id, type, count, value) {
    short(cursor, id);
    short(cursor + 2, type);
    long(cursor + 4, count);
    long(cursor + 8, value);
    cursor += 12;
  }
  tag(256, 4, 1, width);
  tag(257, 4, 1, height);
  tag(258, 3, samples, bitsOffset);
  tag(259, 3, 1, 1);
  tag(262, 3, 1, 2);
  tag(273, 4, stripCount, stripCount === 1 ? pixelsAt : offsetsAt);
  tag(274, 3, 1, 1);
  tag(277, 3, 1, samples);
  tag(278, 4, 1, rowsPerStrip);
  tag(279, 4, stripCount, stripCount === 1 ? width * height * samples : countsAt);
  tag(284, 3, 1, 1);
  tag(296, 3, 1, 1);
  tag(338, 3, 1, 2);
  for (let i = 0; i < samples; i += 1) short(bitsOffset + (i * 2), 8);

  const context = canvas.getContext('2d');
  const parts = [header];
  let offset = pixelsAt;
  for (let strip = 0; strip < stripCount; strip += 1) {
    const y = strip * rowsPerStrip;
    const pixels = context.getImageData(0, y, width, Math.min(rowsPerStrip, height - y)).data;
    if (stripCount > 1) {
      long(offsetsAt + strip * 4, offset);
      long(countsAt + strip * 4, pixels.byteLength);
    }
    parts.push(pixels);
    offset += pixels.byteLength;
  }
  return new Blob(parts, { type: 'image/tiff' });
}

async function exportPhoto() {
  if (!canExport()) return;
  const { result, original } = state;
  const format = ui.format.value;
  const quality = Number(ui.quality.value) / 100;
  const extension = format === 'jpeg' ? 'jpg' : format;
  const factor = sizeFor(original, result.config).factor;
  const suggestedName = `${original.name.replace(/\.[^.]+$/, '')}-${factor}x.${extension}`;
  setError();
  state.saving = true;
  state.saved = '';
  renderControls();

  let canvas;
  try {
    let file = result.blob;
    if (format !== 'png' || file?.type !== 'image/png') {
      canvas = draw(result.image, result.width, result.height);
      if (format === 'tiff') {
        file = createTiff(canvas);
      } else if (format === 'jpeg') {
        const context = canvas.getContext('2d');
        context.globalCompositeOperation = 'destination-over';
        context.fillStyle = '#fff';
        context.fillRect(0, 0, canvas.width, canvas.height);
        file = await toBlob(canvas, 'image/jpeg', quality);
      } else {
        file = await toBlob(canvas);
      }
    }
    if (api) {
      const saved = await api.save({ suggestedName, format, bytes: new Uint8Array(await file.arrayBuffer()) });
      if (saved) state.saved = saved.name;
    } else {
      const download = document.createElement('a');
      download.download = suggestedName;
      download.href = URL.createObjectURL(file);
      download.click();
      setTimeout(() => URL.revokeObjectURL(download.href), 10_000);
    }
  } catch (error) {
    setError(error.message || 'Не удалось сохранить результат.');
  } finally {
    if (canvas) release(canvas);
    state.saving = false;
    renderControls();
  }
}

for (const allowed of modes) {
  ui[`mode-${allowed}`].addEventListener('click', () => {
    state.mode = allowed;
    renderControls();
  });
}

function zoom(factor) {
  if (!state.original) return;
  state.zoom = Math.min(4, Math.max(1, state.zoom * factor));
  renderControls();
}

ui['zoom-out'].addEventListener('click', () => zoom(0.8));
ui['zoom-in'].addEventListener('click', () => zoom(1.25));
ui['zoom-fit'].addEventListener('click', () => zoom(0));
ui['split-range'].addEventListener('input', (event) => {
  state.split = Number(event.target.value);
  ui['image-stage'].style.setProperty('--split', `${state.split}%`);
});
ui['open-button'].addEventListener('click', () => api ? openPhoto() : ui['file-input'].click());
ui['file-input'].addEventListener('change', () => {
  const file = ui['file-input'].files[0];
  if (file) openPhoto(file);
  ui['file-input'].value = '';
});

document.addEventListener('dragover', (event) => event.preventDefault());
document.addEventListener('drop', (event) => event.preventDefault());
let dropDepth = 0;
ui['drop-zone'].addEventListener('dragenter', (event) => {
  if (!event.dataTransfer.types.includes('Files')) return;
  dropDepth += 1;
  ui['drop-zone'].classList.add('is-dragging');
});
ui['drop-zone'].addEventListener('dragleave', () => {
  dropDepth = Math.max(0, dropDepth - 1);
  if (!dropDepth) ui['drop-zone'].classList.remove('is-dragging');
});
ui['drop-zone'].addEventListener('drop', (event) => {
  event.preventDefault();
  dropDepth = 0;
  ui['drop-zone'].classList.remove('is-dragging');
  const file = event.dataTransfer.files[0];
  if (file) openPhoto(file);
});

for (const id of ['model', 'scale', 'double-pass', 'denoise', 'sharpness', 'saturation', 'format', 'quality']) {
  ui[id].addEventListener('input', () => {
    if (id !== 'format' && id !== 'quality') state.saved = '';
    renderControls();
  });
}
ui.reset.addEventListener('click', () => {
  for (const key of ['model', 'scale', 'denoise', 'sharpness', 'saturation']) ui[key].value = defaults[key];
  ui['double-pass'].checked = defaults.double;
  state.saved = '';
  renderControls();
});
ui.render.addEventListener('click', upscale);
ui.save.addEventListener('click', exportPhoto);
ui.cancel.addEventListener('click', cancel);

document.addEventListener('keydown', (event) => {
  if (event.key === 'Escape' && state.job) cancel();
  if (!event.ctrlKey && !event.metaKey) return;
  const shortcuts = {
    KeyO: () => ui['open-button'].click(),
    KeyS: exportPhoto,
    Enter: upscale,
    NumpadEnter: upscale,
    Digit0: () => zoom(0),
    Numpad0: () => zoom(0),
    Equal: () => zoom(1.25),
    NumpadAdd: () => zoom(1.25),
    Minus: () => zoom(0.8),
    NumpadSubtract: () => zoom(0.8),
  };
  if (shortcuts[event.code]) {
    event.preventDefault();
    shortcuts[event.code]();
  }
});

api?.onProgress(({ id, value, backend }) => {
  const { job } = state;
  if (!job || job.id !== id || job.canceled || !job.pass || !Number.isFinite(value) || value < 0 || value > 1) return;
  job.modelStage = (backend === 'models-download' || backend === 'models-verify') ? backend : null;
  if (job.modelStage) {
    job.modelProgress = value;
    renderProgress();
    return;
  }
  if (backend) job.backend = backend;
  job.progressKnown ||= value > 0;
  setProgress(job, job.start + (value * job.length));
});

ui['model-import'].addEventListener('click', async () => {
  if (state.job || state.importingModels) return;
  state.importingModels = true;
  setError();
  renderControls();
  try {
    if (await api.chooseModelArchive()) state.modelsReady = true;
  } catch (error) {
    setError(error.message);
  } finally {
    state.importingModels = false;
    renderControls();
  }
});

renderControls();
void refreshModelStatus();
(async function startDemo() {
  try {
    const original = await loadImage('assets/demo.jpg');
    if (state.revision) return;
    showPhoto({ ...original, name: 'Демонстрация.jpg', demo: true });
    const revision = state.revision;
    const result = await loadImage('assets/demo-result.jpg');
    if (state.revision === revision && !state.job && !state.result) showResult({ ...result, config: defaults });
  } catch {
    // The drop target stays available if the bundled demo is missing.
  }
})();

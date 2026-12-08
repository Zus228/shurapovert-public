'use strict';
window.CheckpointModel = (() => {
  const checkpointSize = 4_885_111;
  const checkpoints = new Map([
    ['8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292', 'general'],
    ['1641f8c4464b9f097c9fdda5589273713f67cf59f3d909e0bd688f0cee269dca', 'weak'],
  ]);
  const pending = new Map();

  async function sha256(bytes) {
    if (!window.crypto?.subtle) throw Error('Открой приложение по HTTPS для проверки файлов модели.');
    const digest = await window.crypto.subtle.digest('SHA-256', bytes);
    return Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('');
  }

  async function add(files) {
    for (const file of files) {
      if (file.size !== checkpointSize) throw Error('Выбери точные файлы Real-ESRGAN из ссылок выше.');
      const bytes = await file.arrayBuffer();
      const checkpoint = checkpoints.get(await sha256(bytes));
      if (!checkpoint) throw Error('Контрольная сумма весов не совпала. Скачай файл заново из ссылки выше.');
      pending.set(checkpoint, bytes);
    }
    if (pending.size < 2) {
      return { next: pending.has('general') ? 'realesr-general-wdn-x4v3.pth' : 'realesr-general-x4v3.pth' };
    }
    const model = await assemble(pending.get('general'), pending.get('weak'));
    pending.clear();
    return { model };
  }

  async function readAsset(filename) {
    const response = await fetch(new URL('model-setup/' + filename, document.baseURI), { credentials:'omit' });
    if (!response.ok) throw Error('Не удалось открыть файлы сборки модели. Обнови страницу и повтори.');
    return response;
  }

  async function assemble(general, weak) {
    if (typeof DecompressionStream !== 'function') throw Error('Для подготовки модели обнови браузер.');
    const [mapResponse, graphResponse] = await Promise.all([
      readAsset('graph-map.json'), readAsset('graph.onnx.gz'),
    ]);
    const manifest = await mapResponse.json();
    const graph = await new Response(graphResponse.body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
    if (graph.byteLength !== manifest.modelBytes || await sha256(graph) !== manifest.templateSha256) {
      throw Error('Шаблон модели повреждён. Обнови страницу и повтори.');
    }

    const result = new DataView(graph);
    const original = new DataView(general);
    const denoise = new DataView(weak);
    for (const [output, first, second, size] of manifest.offsets) {
      for (let index = 0; index < size; index += 4) {
        // Match the two float32 multiply operations and the float32 addition in PyTorch.
        const a = Math.fround(original.getFloat32(first + index, true) * .5);
        const b = Math.fround(denoise.getFloat32(second + index, true) * .5);
        result.setFloat32(output + index, a + b, true);
      }
    }
    if (await sha256(graph) !== manifest.modelSha256) {
      throw Error('Полученная модель отличается от исходной. Подключение остановлено.');
    }
    return new Blob([graph], { type:'application/octet-stream' });
  }

  return { add };
})();

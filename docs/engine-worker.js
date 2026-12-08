/* Шураповерт browser inference. Local Real-ESRGAN ×4 / ONNX Runtime WASM.
 * Photographs and model weights stay local; network reads load the bundled runtime assets.
 * The host creates a classic Blob worker and sets self.ASSET_BASE to the package base URL.
 * Cancel by terminating the worker. No cross-origin isolation or SharedArrayBuffer is required.
 */
'use strict';
const ENGINE_LIMITS = Object.freeze({inputPixels: 4_000_000, outputPixels: 32_000_000, edge: 8192, tile: 128, padding: 34});
let enginePromise;
let active = false;
const clamp = (value, low, high) => Math.min(high, Math.max(low, value));
function parameter(value, fallback, low, high) {
  if (value === undefined) return fallback;
  if (typeof value !== 'number' || !Number.isFinite(value)) throw Error('Настройки изображения недействительны.');
  return clamp(value, low, high);
}
function validateRequest(request) {
  const {id,width,height,scale,pixels}=request || {};
  if (typeof id !== 'string' || !id || id.length > 100 || !Number.isSafeInteger(width) || !Number.isSafeInteger(height) ||
      width < 1 || height < 1 || ![2,4].includes(scale) || width*height > ENGINE_LIMITS.inputPixels ||
      width*scale > ENGINE_LIMITS.edge || height*scale > ENGINE_LIMITS.edge || width*height*scale*scale > ENGINE_LIMITS.outputPixels ||
      !(pixels instanceof ArrayBuffer) || pixels.byteLength !== width*height*4) {
    throw Error('Размер изображения недопустим. Уменьшите фото или выберите масштаб 2×.');
  }
  return {id,width,height,scale,pixels,portableOutput:request.portableOutput===true,denoise:parameter(request.denoise,0,0,100),sharpness:parameter(request.sharpness,0,0,100),saturation:parameter(request.saturation,100,0,200)};
}
function tilePlan(width,height,core=ENGINE_LIMITS.tile,padding=ENGINE_LIMITS.padding) {
  if(!Number.isSafeInteger(width)||!Number.isSafeInteger(height)||width<1||height<1||!Number.isSafeInteger(core)||core<1||!Number.isSafeInteger(padding)||padding<0)throw Error('Неверные размеры фрагментов изображения.');
  const tiles=[];
  for(let y=0;y<height;y+=core) for(let x=0;x<width;x+=core) {
    const w=Math.min(core,width-x),h=Math.min(core,height-y),left=Math.max(0,x-padding),top=Math.max(0,y-padding);
    tiles.push({x,y,w,h,left,top,width:Math.min(width,x+w+padding)-left,height:Math.min(height,y+h+padding)-top});
  }
  return tiles;
}
function progress(id,value,stage) { self.postMessage({type:'progress',id,value:clamp(value,0,1),stage}); }
function assetURL(relative) {
  const base=new URL(self.ASSET_BASE);
  if (!['http:','https:'].includes(base.protocol) || base.username || base.password || !base.pathname.endsWith('/')) throw Error('Адрес файлов приложения недействителен.');
  return new URL(relative,base).href;
}
// Sizes are pinned to the files in vendor-manifest.json. Allocate once per
// response and report bytes as they arrive, even when a download is slow.
const ENGINE_ASSETS = [
  ['vendor/ort.wasm.min.js', 53796],
  ['vendor/ort-wasm-simd-threaded.mjs', 24738],
  ['vendor/ort-wasm-simd-threaded.wasm.gz', 3792479]
];
const WASM_SIZE = 14_848_852;
const LOAD_IDLE_MS = 30_000;
const assetError = (message, retryable = false) => Object.assign(new Error(message), {retryable});

async function fetchAsset(path, size, onBytes) {
  const controller = new AbortController();
  let timeout;
  function refreshTimeout() {
    clearTimeout(timeout);
    timeout = setTimeout(() => controller.abort(), LOAD_IDLE_MS);
  }
  refreshTimeout();
  try {
    let response;
    try {
      response = await fetch(assetURL(path), {
        credentials: 'omit', mode: 'cors', cache: 'no-store', signal: controller.signal
      });
    } catch {
      throw assetError('Загрузка модели прервалась. Проверьте соединение и повторите.', true);
    }
    if ([401, 403, 404, 410].includes(response.status)) {
      throw assetError('Файлы модели недоступны. Откройте приложение заново через сайт.');
    }
    if (!response.ok || !response.body) {
      throw assetError('Сервер не отдал файлы модели. Попробуйте ещё раз.', response.status >= 500 || response.status === 408);
    }
    const buffer = new Uint8Array(size);
    const reader = response.body.getReader();
    let received = 0;
    for (;;) {
      let chunk;
      try {
        chunk = await reader.read();
      } catch {
        throw assetError('Загрузка модели прервалась. Проверьте соединение и повторите.', true);
      }
      if (chunk.done) break;
      if (!chunk.value.length) continue;
      refreshTimeout();
      if (received + chunk.value.length > size) throw assetError('Размер файла модели отличается от ожидаемого. Откройте приложение заново.');
      buffer.set(chunk.value, received);
      received += chunk.value.length;
      onBytes(received);
    }
    if (received !== size) throw assetError('Файл модели загрузился не полностью. Попробуйте ещё раз.', true);
    return buffer;
  } finally {
    clearTimeout(timeout);
    controller.abort();
  }
}

async function loadEngine(model, onProgress) {
  if (typeof DecompressionStream !== 'function') {
    throw Error('Для запуска ИИ обновите браузер или скачайте приложение для компьютера.');
  }
  if (!(model instanceof Blob) || model.size !== 4_866_419) {
    throw Error('Выбери проверенный ONNX-файл модели.');
  }
  const total = ENGINE_ASSETS.reduce((sum, [, size]) => sum + size, 0);
  const loaded = ENGINE_ASSETS.map(() => 0);
  let lastReport = -Infinity;
  function report(stage = 'Загружаю движок ИИ', force = false) {
    const now = performance.now();
    if (!force && now - lastReport < 100) return;
    lastReport = now;
    const received = loaded.reduce((sum, value) => sum + value, 0);
    const mb = bytes => (bytes / 1e6).toFixed(1).replace('.', ',');
    onProgress?.(.08 * received / total, stage + ' · ' + mb(received) + ' / ' + mb(total) + ' МБ');
  }
  report(undefined, true);
  const [modelBuffer, scriptBytes, moduleBytes, packedWasm] = await Promise.all([
    model.arrayBuffer(),
    ...ENGINE_ASSETS.map(async ([path, size], index) => {
      const onBytes = bytes => {
        loaded[index] = bytes;
        report();
      };
      try {
        return await fetchAsset(path, size, onBytes);
      } catch (error) {
        if (!error.retryable) throw error;
        loaded[index] = 0;
        report('Повторяю загрузку движка ИИ', true);
        return fetchAsset(path, size, onBytes);
      }
    })
  ]);
  onProgress?.(.09, 'Запускаю Real-ESRGAN');
  const scriptUrl = URL.createObjectURL(new Blob([scriptBytes], {type: 'text/javascript'}));
  const moduleUrl = URL.createObjectURL(new Blob([moduleBytes], {type: 'text/javascript'}));
  try {
    // Local Blob URLs keep the portal isolation policy intact.
    importScripts(scriptUrl);
    const stream = new Blob([packedWasm]).stream().pipeThrough(new DecompressionStream('gzip'));
    const wasm = await new Response(stream).arrayBuffer();
    if (wasm.byteLength !== WASM_SIZE) throw Error('Unexpected decompressed WASM size.');
    ort.env.wasm.numThreads = 1;
    ort.env.wasm.proxy = false;
    ort.env.logLevel = 'error';
    ort.env.wasm.wasmPaths = {mjs: moduleUrl};
    ort.env.wasm.wasmBinary = new Uint8Array(wasm);
    const session = await ort.InferenceSession.create(new Uint8Array(modelBuffer), {
      executionProviders: ['wasm'], graphOptimizationLevel: 'all', executionMode: 'sequential',
      enableCpuMemArena: true, enableMemPattern: true
    });
    ort.env.wasm.wasmBinary = undefined;
    if (session.inputNames.length !== 1 || session.outputNames.length !== 1) {
      await session.release();
      throw Error('Unexpected AI model inputs or outputs.');
    }
    return {session, ort, backend: 'Real-ESRGAN General ×4 · WebAssembly'};
  } catch (error) {
    console.error('Upscaler runtime initialization failed', error);
    throw Error('Не удалось запустить ИИ в этом браузере. Попробуйте перезапустить приложение или скачать версию для компьютера.', {cause: error});
  } finally {
    URL.revokeObjectURL(scriptUrl);
    URL.revokeObjectURL(moduleUrl);
  }
}

// One-row ring buffers keep filters independent of tile boundaries without a full-size image copy.
function filterRgb(pixels,width,height,{denoise=0,sharpness=0,saturation=100}={}) {
  if(!denoise&&!sharpness&&saturation===100) return pixels;
  const stride=width*4, noise=denoise/150, threshold=8+denoise*0.48, sharp=sharpness/85, sat=saturation/100;
  let previous=pixels.slice(0,stride),current=pixels.slice(0,stride),next=pixels.slice(Math.min(1,height-1)*stride,Math.min(2,height)*stride);
  for(let y=0;y<height;y++) {
    for(let x=0;x<width;x++) {
      const col=x*4,out=y*stride+col,alpha=current[col+3];
      if(!alpha){pixels[out]=pixels[out+1]=pixels[out+2]=0;continue;}
      let r=current[col],g=current[col+1],b=current[col+2];
      if(denoise||sharpness) {
        const neighbors=[[current,Math.max(0,col-4)],[current,Math.min(stride-4,col+4)],[previous,col],[next,col]];
        let sr=0,sg=0,sb=0,weight=0;
        for(const [row,index]of neighbors) {
          const a=row[index+3]/255;
          sr+=row[index]*a;sg+=row[index+1]*a;sb+=row[index+2]*a;weight+=a;
        }
        if(weight>0) {
          const dr=r-sr/weight,dg=g-sg/weight,db=b-sb/weight;
          const amount=sharp-noise*Math.max(0,1-Math.max(Math.abs(dr),Math.abs(dg),Math.abs(db))/threshold);
          r+=dr*amount;g+=dg*amount;b+=db*amount;
        }
      }
      if(saturation!==100){const luma=.2126*r+.7152*g+.0722*b;r=luma+(r-luma)*sat;g=luma+(g-luma)*sat;b=luma+(b-luma)*sat;}
      pixels[out]=r;pixels[out+1]=g;pixels[out+2]=b;
    }
    const spare=previous;previous=current;current=next;next=spare;
    const start=Math.min(y+2,height-1)*stride;
    // For the bottom edge the original last row is already in `current`.
    if(y+2>=height)next.set(current);else next.set(pixels.subarray(start,start+stride));
  }
  return pixels;
}
function alphaAt(pixels,width,height,x,y) {
  const xx=clamp(x,0,width-1),yy=clamp(y,0,height-1),x0=Math.floor(xx),y0=Math.floor(yy),x1=Math.min(x0+1,width-1),y1=Math.min(y0+1,height-1),fx=xx-x0,fy=yy-y0;
  const a=pixels[(y0*width+x0)*4+3]*(1-fx)+pixels[(y0*width+x1)*4+3]*fx;
  const b=pixels[(y1*width+x0)*4+3]*(1-fx)+pixels[(y1*width+x1)*4+3]*fx;
  return a*(1-fy)+b*fy;
}
async function upscalePass(engine,pixels,width,height,onProgress,{core=ENGINE_LIMITS.tile,padding=ENGINE_LIMITS.padding,scale=4}={}) {
  const outWidth=width*scale,outHeight=height*scale;
  if(![2,4].includes(scale)||!Number.isSafeInteger(width)||!Number.isSafeInteger(height)||width<1||height<1||width*height>ENGINE_LIMITS.inputPixels||outWidth*outHeight>ENGINE_LIMITS.outputPixels||outWidth>ENGINE_LIMITS.edge||outHeight>ENGINE_LIMITS.edge||pixels.length!==width*height*4)throw Error('Размер изображения недопустим.');
  const output=new Uint8ClampedArray(outWidth*outHeight*4),tiles=tilePlan(width,height,core,padding),factor=4/scale;
  for(let index=0;index<tiles.length;index++) {
    const tile=tiles[index],plane=tile.width*tile.height,input=new Float32Array(plane*3);
    for(let y=0;y<tile.height;y++)for(let x=0;x<tile.width;x++){
      const from=((tile.top+y)*width+tile.left+x)*4,to=y*tile.width+x;
      input[to]=pixels[from]/255;input[plane+to]=pixels[from+1]/255;input[plane*2+to]=pixels[from+2]/255;
    }
    let tensor,outputs;
    try {
      tensor=new engine.ort.Tensor('float32',input,[1,3,tile.height,tile.width]);
      outputs=await engine.session.run({[engine.session.inputNames[0]]:tensor});
      const prediction=outputs[engine.session.outputNames[0]],rowWidth=tile.width*4,outputPlane=rowWidth*tile.height*4;
      if(!prediction||prediction.dims.join()!==[1,3,tile.height*4,tile.width*4].join()||prediction.data.length!==outputPlane*3)throw Error('ИИ-модель вернула неверный размер изображения.');
      const values=prediction.data,cropX=(tile.x-tile.left)*4,cropY=(tile.y-tile.top)*4;
      for(let y=0;y<tile.h*scale;y++)for(let x=0;x<tile.w*scale;x++){
        const ox=tile.x*scale+x,oy=tile.y*scale+y,to=(oy*outWidth+ox)*4;
        for(let channel=0;channel<3;channel++){
          let sum=0;
          for(let dy=0;dy<factor;dy++)for(let dx=0;dx<factor;dx++){
            const value=values[channel*outputPlane+(cropY+y*factor+dy)*rowWidth+cropX+x*factor+dx];
            if(!Number.isFinite(value))throw Error('ИИ-модель вернула повреждённые пиксели.');
            sum+=clamp(value,0,1)*255;
          }
          output[to+channel]=sum/(factor*factor);
        }
        output[to+3]=alphaAt(pixels,width,height,(ox+.5)/scale-.5,(oy+.5)/scale-.5);
        if(!output[to+3])output[to]=output[to+1]=output[to+2]=0;
      }
    }finally{tensor?.dispose();if(outputs)for(const value of new Set(Object.values(outputs)))value.dispose();}
    onProgress?.((index+1)/tiles.length);
    // Yield between tiles: errors/messages remain observable; hard cancel is Worker.terminate().
    await new Promise(resolve=>setTimeout(resolve,0));
  }
  return output;
}

// Keep the full result off canvas where older mobile WebKit limits the backing
// store, and avoid another copy of the full RGBA image in the display thread.
const CANVAS_EDGE = 4096;
const PREVIEW_EDGE = 2048;
const PREVIEW_PIXELS = 2_000_000;
const PNG_SIGNATURE = new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]);
const CRC_TABLE = Uint32Array.from({length: 256}, (_, value) => {
  for (let bit = 0; bit < 8; bit++) {
    value = (value >>> 1) ^ (value & 1 ? 0xedb88320 : 0);
  }
  return value;
});

function canvasResultFits(width, height) {
  return width <= CANVAS_EDGE && height <= CANVAS_EDGE;
}

function pngChunk(type, bytes) {
  const header = new Uint8Array(8);
  new DataView(header.buffer).setUint32(0, bytes.length);
  let crc = 0xffffffff;
  for (let index = 0; index < type.length; index++) {
    const code = type.charCodeAt(index);
    header[4 + index] = code;
    crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ code) & 255];
  }
  for (const byte of bytes) {
    crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ byte) & 255];
  }
  const footer = new Uint8Array(4);
  new DataView(footer.buffer).setUint32(0, crc ^ 0xffffffff);
  return new Blob([header, bytes, footer]);
}

async function encodePng(pixels, width, height, onProgress) {
  if (typeof CompressionStream !== 'function') {
    throw Error('Для сохранения большого фото обновите браузер.');
  }
  const rowBytes = width * 4;
  const rowBytesWithFilter = rowBytes + 1;
  const rowsPerChunk = Math.max(1, Math.floor((256 * 1024) / rowBytesWithFilter));
  let row = 0;
  const scanlines = new ReadableStream({
    pull(controller) {
      const end = Math.min(height, row + rowsPerChunk);
      const chunk = new Uint8Array((end - row) * rowBytesWithFilter);
      let offset = 0;
      for (; row < end; row++) {
        const start = row * rowBytes;
        chunk[offset++] = 1; // PNG Sub filter: difference from the same channel one pixel left.
        chunk.set(pixels.subarray(start, start + 4), offset);
        for (let index = 4; index < rowBytes; index++) {
          chunk[offset + index] = pixels[start + index] - pixels[start + index - 4];
        }
        offset += rowBytes;
      }
      controller.enqueue(chunk);
      onProgress?.(row / height);
      if (row === height) controller.close();
    }
  });
  const ihdr = new Uint8Array(13);
  const dimensions = new DataView(ihdr.buffer);
  dimensions.setUint32(0, width);
  dimensions.setUint32(4, height);
  ihdr[8] = 8; // 8 bits per channel.
  ihdr[9] = 6; // RGBA.
  const parts = [PNG_SIGNATURE, pngChunk('IHDR', ihdr), pngChunk('sRGB', new Uint8Array([0]))];
  const compressed = scanlines.pipeThrough(new CompressionStream('deflate')).getReader();
  try {
    for (;;) {
      const {done, value} = await compressed.read();
      if (done) break;
      if (value.length) parts.push(pngChunk('IDAT', value));
    }
  } finally {
    compressed.releaseLock();
  }
  parts.push(pngChunk('IEND', new Uint8Array()));
  return new Blob(parts, {type: 'image/png'});
}

function makePreview(pixels, width, height) {
  const scale = Math.min(1, PREVIEW_EDGE / Math.max(width, height), Math.sqrt(PREVIEW_PIXELS / (width * height)));
  const previewWidth = Math.max(1, Math.floor(width * scale));
  const previewHeight = Math.max(1, Math.floor(height * scale));
  const preview = new Uint8ClampedArray(previewWidth * previewHeight * 4);
  // Average premultiplied colors over each block of source pixels. This keeps
  // fine detail from aliasing and prevents hidden colors from tinting edges.
  for (let y = 0; y < previewHeight; y++) {
    const top = Math.floor(y * height / previewHeight);
    const bottom = Math.floor((y + 1) * height / previewHeight);
    for (let x = 0; x < previewWidth; x++) {
      const left = Math.floor(x * width / previewWidth);
      const right = Math.floor((x + 1) * width / previewWidth);
      let alpha = 0, red = 0, green = 0, blue = 0;
      for (let row = top; row < bottom; row++) {
        for (let col = left; col < right; col++) {
          const offset = (row * width + col) * 4;
          const weight = pixels[offset + 3];
          alpha += weight;
          red += pixels[offset] * weight;
          green += pixels[offset + 1] * weight;
          blue += pixels[offset + 2] * weight;
        }
      }
      const index = (y * previewWidth + x) * 4;
      if (alpha) {
        preview[index] = red / alpha;
        preview[index + 1] = green / alpha;
        preview[index + 2] = blue / alpha;
        preview[index + 3] = alpha / ((bottom - top) * (right - left));
      }
    }
  }
  return {previewPixels: preview.buffer, previewWidth, previewHeight};
}

async function outputPayload(pixels, width, height, onProgress, portableOutput = false) {
  if (!portableOutput && canvasResultFits(width, height)) return {pixels: pixels.buffer};
  const png = await encodePng(pixels, width, height, onProgress);
  return {png, ...makePreview(pixels, width, height)};
}

async function run(request) {
  const data=validateRequest(request),{id,width,height,scale}=data;
  enginePromise ??= loadEngine(request.model, (value, stage) => progress(id, value, stage));
  const engine = await enginePromise;
  progress(id,.1,'Подготовка фото');
  const pixels=new Uint8ClampedArray(data.pixels);
  filterRgb(pixels,width,height,{denoise:data.denoise});
  const output=await upscalePass(engine,pixels,width,height,v=>progress(id,.1+v*.8,`Real-ESRGAN · увеличение ${scale}×`),{scale});
  progress(id,.92,'Резкость и цвет');
  const resultWidth = width * scale;
  const resultHeight = height * scale;
  filterRgb(output,resultWidth,resultHeight,{sharpness:data.sharpness,saturation:data.saturation});
  let lastProgress = -1;
  const payload = await outputPayload(output, resultWidth, resultHeight, fraction => {
    const now = performance.now();
    if (lastProgress < 0 || now - lastProgress >= 250 || fraction === 1) {
      progress(id, .94 + fraction * .05, 'Сохранение PNG');
      lastProgress = now;
    }
  }, data.portableOutput);
  progress(id,1,'Готово');
  return {type:'done',id,width:resultWidth,height:resultHeight,backend:engine.backend,...payload};
}
if(typeof self!=='undefined')self.onmessage=async(event)=>{
  const request=event.data;
  if(request?.type!=='run')return;
  if(active){self.postMessage({type:'error',id:request.id,message:'Дождитесь завершения обработки.'});return;}
  active=true;
  try{const result=await run(request);self.postMessage(result,[result.previewPixels??result.pixels]);}
  catch(error){self.postMessage({type:'error',id:request.id,message:error?.message||'Не удалось обработать изображение.'});}
  finally{active=false;}
};
if(typeof module!=='undefined'&&module.exports)module.exports={ENGINE_LIMITS,validateRequest,tilePlan,filterRgb,alphaAt,upscalePass,loadEngine,run,outputPayload};

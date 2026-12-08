(function(){
  'use strict';
  const C=window.UpscalerCore,$=id=>document.getElementById(id);
  const memoryConstrained=matchMedia('(pointer:coarse)').matches||innerWidth<=600;
  const state={source:null,result:null,worker:null,workerUrl:null,fetchAbort:null,busy:false,opening:false,clipboardReading:false,revision:0,job:0,exportGeneration:0,exportUrl:null,resultUrl:null,view:'compare',zoom:'fit',timer:null,started:0,model:null};
  const modelSha256='cd122842f30479a6cb9a98949f7d9b750891ab47d70c04cff0186db94647f265';
  const modelSize=4_866_419;
  const settings=()=>({scale:Number($('scale').value),denoise:Number($('denoise').value),sharpness:Number($('sharpness').value),saturation:Number($('saturation').value)});
  const equal=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
  const size=n=>n>=1048576?(n/1048576).toFixed(1)+' МиБ':Math.ceil(n/1024)+' КиБ';
  const status=(text,error=false)=>{$('status').textContent=text;$('status').classList.toggle('error',error);};
  const revoke=url=>{if(url)URL.revokeObjectURL(url);};
  function limitError(){if(!state.source)return '';try{C.outputSize(state.source.width,state.source.height,settings().scale);return '';}catch(error){return error.message;}}
  function render(){
    const config=settings(),problem=limitError(),stale=state.result&&!equal(state.result.config,config);
    $('controls').disabled=state.busy||state.opening;$('run').disabled=!state.model||!state.source||state.busy||state.opening||!!problem;
    $('run').hidden=state.busy;$('cancel').hidden=!state.busy;$('progress-area').hidden=!state.busy;
    $('run').firstChild.textContent=state.result?'Обновить результат ':'Улучшить фото ';
    $('demo').disabled=state.opening;$('open').disabled=state.opening;$('replace').disabled=state.opening;
    $('paste-empty').disabled=state.opening||state.clipboardReading;$('paste-again').disabled=state.opening||state.clipboardReading;$('paste-again').hidden=!state.source;
    $('validation').hidden=!problem;$('validation').textContent=problem;
    $('target-size').textContent=state.source?`${state.source.width*config.scale} × ${state.source.height*config.scale} пикселей`:'Выбери фото для расчёта размера';
    $('file-name').textContent=state.source?.name||'Пока без фото';
    $('dimensions').textContent=state.source?`${state.source.width} × ${state.source.height}${state.result?' → '+state.result.width+' × '+state.result.height:''}${stale?' · настройки изменены':''}`:'Результат появится здесь';
    $('replace').hidden=!state.source;$('empty').hidden=!!state.source;$('preview-wrap').hidden=!state.source;$('compare-controls').hidden=!state.result;
    $('preview-tools').hidden=!state.source;
    $('preview-hint').textContent=state.result?.previewWidth
      ? 'Предпросмотр уменьшен. Скачиваемый файл сохраняет полный размер.'
      : 'Для проверки деталей выбери 100% или 200%. Увеличенное фото можно прокручивать.';
    $('format').disabled=Boolean(state.result?.pngOnly);
    $('download').setAttribute('aria-disabled',String(!state.exportUrl));
    updateView();
  }
  function settingsChanged(){render();if(state.result&&!equal(state.result.config,settings()))status('Настройки изменены. Нажми «Обновить результат». Скачать пока можно предыдущий результат.');else if(state.result)status('Эти настройки совпадают с готовым результатом. Его можно скачать.');}
  function updateView(){
    const stage=$('image-stage');stage.dataset.view=state.result?state.view:'before';stage.style.setProperty('--split',$('split').value+'%');
    document.querySelectorAll('button[data-view]').forEach(button=>button.setAttribute('aria-pressed',String(button.dataset.view===state.view)));
    document.querySelectorAll('[data-preview-zoom]').forEach(button=>button.setAttribute('aria-pressed',String(button.dataset.previewZoom===state.zoom)));
    $('split').disabled=!state.result||state.view!=='compare';$('compare-handle').disabled=$('split').disabled;
    $('compare-handle').setAttribute('aria-valuenow',$('split').value);$('compare-handle').setAttribute('aria-valuetext',`${$('split').value}% исходника`);
    if(state.source){
      const rect=$('preview-wrap').getBoundingClientRect(),padding=innerWidth<=760?28:40;
      const aspect=state.source.width/state.source.height;
      const referenceWidth=state.result?.previewWidth||state.result?.width||state.source.width;
      const w=state.zoom==='fit'?Math.max(1,Math.min(rect.width-padding,(rect.height-padding)*aspect)):referenceWidth*Number(state.zoom)/100;
      stage.style.width=w+'px';
      stage.style.height=w/aspect+'px';
      $('preview-zoom-label').textContent=`Просмотр ${Math.round(w/referenceWidth*100)}%`;
    }
  }
  function setPreviewZoom(value){
    if(!state.source||!['fit','100','200'].includes(value))return;
    const wrap=$('preview-wrap'),stage=$('image-stage'),viewport=wrap.getBoundingClientRect(),before=stage.getBoundingClientRect();
    const centerX=viewport.left+viewport.width/2,centerY=viewport.top+viewport.height/2;
    const x=before.width?Math.max(0,Math.min(1,(centerX-before.left)/before.width)):.5,y=before.height?Math.max(0,Math.min(1,(centerY-before.top)/before.height)):.5;
    state.zoom=value;updateView();const after=stage.getBoundingClientRect();
    wrap.scrollLeft+=after.left+x*after.width-centerX;wrap.scrollTop+=after.top+y*after.height-centerY;
  }
  function setSplit(value){const next=Number(value);if(!Number.isFinite(next))return;$('split').value=String(Math.max(0,Math.min(100,next)));updateView();}
  let splitPointer=null;
  function startSplitDrag(event){
    if(!state.result||state.view!=='compare'||splitPointer!==null||event.isPrimary===false||(event.button!==undefined&&event.button!==0))return;
    splitPointer=event.pointerId;$('compare-handle').setPointerCapture(event.pointerId);event.preventDefault();moveSplitDrag(event);
  }
  function moveSplitDrag(event){
    if(splitPointer!==event.pointerId||!state.result||state.view!=='compare')return;
    const rect=$('image-stage').getBoundingClientRect();if(rect.width>0)setSplit((event.clientX-rect.left)/rect.width*100);event.preventDefault();
  }
  function endSplitDrag(event){
    if(splitPointer!==event.pointerId)return;const pointer=splitPointer;splitPointer=null;
    if($('compare-handle').hasPointerCapture(pointer))$('compare-handle').releasePointerCapture(pointer);
  }
  function handleSplitKey(event){
    if(!state.result||state.view!=='compare')return;const step=event.shiftKey?10:1,current=Number($('split').value);
    const values={ArrowLeft:current-step,ArrowDown:current-step,ArrowRight:current+step,ArrowUp:current+step,Home:0,End:100};
    if(Object.hasOwn(values,event.key)){event.preventDefault();setSplit(values[event.key]);}
  }
  function clearWatchdog(){
    if(state.timer)clearInterval(state.timer);
    state.timer=null;
  }
  function releaseWorker(){
    state.fetchAbort?.abort();
    state.fetchAbort=null;
    state.worker?.terminate();
    state.worker=null;
    revoke(state.workerUrl);
    state.workerUrl=null;
  }
  function stopWorker(){
    releaseWorker();
    clearWatchdog();
  }
  function cancel(message='Обработка остановлена. Можно изменить настройки и начать заново.'){
    state.job++;stopWorker();state.busy=false;status(message);render();
  }
  function clearResult(){
    if(state.result?.canvas)state.result.canvas.width=state.result.canvas.height=1;
    state.result=null;pendingExport=null;revoke(state.resultUrl);state.resultUrl=null;$('result-image').removeAttribute('src');state.exportGeneration++;revoke(state.exportUrl);state.exportUrl=null;$('download').removeAttribute('href');$('download').removeAttribute('download');$('export-size').textContent='Сначала обработай изображение';
  }
  async function decodeFile(file,revision){
    if(!(file instanceof Blob)||file.size<1||file.size>C.MAX_FILE_BYTES)throw Error('Выберите непустое фото размером до 30 МиБ.');
    const header=C.validateImage(C.imageHeader(await file.slice(0,2*1024*1024).arrayBuffer()));
    const url=URL.createObjectURL(file),img=new Image();img.decoding='async';
    try{await new Promise((resolve,reject)=>{const timer=setTimeout(()=>{img.src='';reject(Error('Не удалось открыть фото за 30 секунд. Выберите другой файл.'));},30000);img.onload=()=>{clearTimeout(timer);resolve();};img.onerror=()=>{clearTimeout(timer);reject(Error('Файл повреждён или браузер не поддерживает это изображение.'));};img.src=url;});
      C.validateImage({width:img.naturalWidth,height:img.naturalHeight});
      if(img.naturalWidth*img.naturalHeight!==header.width*header.height)throw Error('Размер изображения не совпадает с его заголовком.');
      if(revision!==state.revision){revoke(url);return null;}
      const canvas=document.createElement('canvas');canvas.width=img.naturalWidth;canvas.height=img.naturalHeight;const context=canvas.getContext('2d',{willReadFrequently:true});if(!context)throw Error('Браузер не смог подготовить изображение.');context.drawImage(img,0,0);return {name:file.name||'Фото',width:canvas.width,height:canvas.height,canvas,url};
    }catch(error){revoke(url);throw error;}
  }
  async function openFile(file,providedRevision){
    if(!file)return;
    if(!file.size||file.size>C.MAX_FILE_BYTES){status('Выберите непустое фото размером до 30 МиБ.',true);return;}
    if(providedRevision!==undefined&&providedRevision!==state.revision)return;
    if(state.busy)cancel();const revision=providedRevision??++state.revision;state.opening=true;closePastePanel();status('Открываю фото…');render();
    try{const source=await decodeFile(file,revision);if(!source)return;if(state.source){revoke(state.source.url);state.source.canvas.width=state.source.canvas.height=1;}clearResult();state.source=source;state.zoom='fit';$('preview-wrap').scrollLeft=$('preview-wrap').scrollTop=0;$('original-image').src=source.url;status('Всё готово. Выбери масштаб и нажми «Улучшить фото».');}
    catch(error){if(revision===state.revision)status(error.message,true);}
    finally{if(revision===state.revision){state.opening=false;render();}}
  }
  const pasteInstructions='Нажми Ctrl+V / ⌘V. На телефоне удерживай поле и выбери «Вставить». Скопируй само фото, а не ссылку.';
  function showPastePanel(message=pasteInstructions){
    $('paste-panel').hidden=false;$('paste-target').textContent='';$('paste-help').textContent=message;$('paste-target').focus();
  }
  function closePastePanel(){
    const focused=$('paste-target').contains(document.activeElement);$('paste-panel').hidden=true;$('paste-target').textContent='';
    if(focused)(state.source?$('paste-again'):$('paste-empty')).focus();
  }
  function clipboardFiles(data){
    const items=Array.from(data?.items||[]).filter(item=>item.kind==='file').map(item=>item.getAsFile()).filter(Boolean);
    return (items.length?items:Array.from(data?.files||[])).filter(file=>file.type?.startsWith('image/')||(!file.type&&/\.(png|jpe?g|webp)$/i.test(file.name||'')));
  }
  function namedClipboardFile(file){
    if(file.name)return file;
    const extension={'image/png':'png','image/jpeg':'jpg','image/webp':'webp'}[file.type]||'png';
    return new File([file],'Из буфера.'+extension,{type:file.type});
  }
  async function handleClipboardPaste(event){
    const target=event.target,inPanel=$('paste-target').contains(target);
    if(!inPanel&&(target?.isContentEditable||/^(INPUT|TEXTAREA)$/i.test(target?.tagName||'')))return;
    const files=clipboardFiles(event.clipboardData);
    if(!files.length){if(inPanel){event.preventDefault();$('paste-target').textContent='';$('paste-help').textContent='В буфере нет фото. Скопируй само изображение, а не текст или ссылку.';}return;}
    event.preventDefault();
    if(files.length!==1){status('Вставляй одно изображение за раз.',true);if(inPanel)$('paste-help').textContent='Вставляй одно изображение за раз.';return;}
    await openFile(namedClipboardFile(files[0]));
  }
  async function pasteFromClipboard(){
    if(state.clipboardReading||state.opening)return;
    const policy=document.permissionsPolicy||document.featurePolicy;
    if(!navigator.clipboard?.read||policy?.allowsFeature('clipboard-read')===false){showPastePanel();return;}
    const revision=++state.revision;state.clipboardReading=true;render();
    try{
      const items=await navigator.clipboard.read();if(revision!==state.revision)return;
      const images=items.map(item=>({item,type:['image/png','image/jpeg','image/webp'].find(type=>item.types.includes(type))||item.types.find(type=>type.startsWith('image/'))})).filter(item=>item.type);
      if(images.length!==1){showPastePanel(images.length?'Вставляй одно изображение за раз.': 'В буфере нет фото. Скопируй изображение и вставь его в это поле.');return;}
      const blob=await images[0].item.getType(images[0].type);if(revision!==state.revision)return;
      await openFile(namedClipboardFile(blob),revision);
    }catch(error){if(revision===state.revision)showPastePanel(pasteInstructions);}
    finally{state.clipboardReading=false;render();}
  }
  async function demo(){
    const revision=++state.revision;if(state.busy)cancel();state.opening=true;render();status('Открываю пример…');
    try{const response=await fetch(new URL('assets/demo.jpg',document.baseURI),{credentials:'omit',signal:AbortSignal.timeout(30000)});if(!response.ok)throw Error('Пример недоступен. Выберите своё фото.');const blob=await response.blob();await openFile(new File([blob],'Пример.jpg',{type:'image/jpeg'}),revision);}
    catch(error){if(revision===state.revision)status(error.message,true);}finally{if(revision===state.revision){state.opening=false;render();}}
  }
  function canvasBlob(canvas,type,quality){
    return new Promise(resolve=>canvas.toBlob(resolve,type,quality));
  }
  async function encodeDownload(result,format,quality){
    if(result.png&&format==='png')return result.png;
    let temporary,sourceUrl;
    try{
      let source=result.canvas;
      if(result.png){
        sourceUrl=URL.createObjectURL(result.png);
        source=new Image();
        source.src=sourceUrl;
        await source.decode();
        if(source.naturalWidth!==result.width||source.naturalHeight!==result.height){
          throw Error('Браузер не смог открыть полный размер для экспорта.');
        }
      }
      let canvas=source;
      if(result.png||format==='jpeg'){
        temporary=document.createElement('canvas');
        temporary.width=result.width;
        temporary.height=result.height;
        const context=temporary.getContext('2d');
        if(!context)throw Error('Недостаточно памяти для экспорта.');
        if(format==='jpeg'){
          context.fillStyle='#fff';
          context.fillRect(0,0,result.width,result.height);
        }
        context.drawImage(source,0,0);
        canvas=temporary;
      }
      const mime='image/'+format;
      const blob=await canvasBlob(canvas,mime,quality);
      if(!blob||blob.type!==mime)throw Error('Браузер не смог сохранить этот формат. Выберите PNG.');
      if(result.png){
        const header=C.imageHeader(await blob.slice(0,2*1024*1024).arrayBuffer());
        if(header.width!==result.width||header.height!==result.height){
          throw Error('Браузер не смог сохранить полный размер. Выберите PNG.');
        }
      }
      return blob;
    }finally{
      if(temporary)temporary.width=temporary.height=1;
      revoke(sourceUrl);
    }
  }
  function showDownloadFormat(format,result){
    $('quality-row').hidden=format==='png';
    $('export-note').textContent=result?.pngOnly
      ? 'Для большого фото здесь доступен PNG в полном размере.'
      : format==='jpeg'?'Прозрачные области станут белыми.':'Прозрачность сохраняется.';
  }
  let exportTask=null,pendingExport=null;
  function prepareDownload(){
    const generation=++state.exportGeneration,result=state.result;revoke(state.exportUrl);state.exportUrl=null;$('download').removeAttribute('href');$('download').setAttribute('aria-disabled','true');
    const format=result?.pngOnly?'png':$('format').value;
    $('format').value=format;
    showDownloadFormat(format,result);
    if(!result){pendingExport=null;$('export-size').textContent='Сначала обработай изображение';return exportTask||Promise.resolve();}
    $('export-size').textContent='Готовлю файл для скачивания…';
    pendingExport={generation,result,format,quality:Number($('quality').value)/100};
    // Canvas encoding cannot be aborted: keep one active encoding and only the latest request.
    if(!exportTask)exportTask=Promise.resolve().then(async()=>{
      try{while(pendingExport){
        const request=pendingExport;pendingExport=null;
        const {generation,result,quality}=request;
        if(generation!==state.exportGeneration||result!==state.result)continue;
        let {format}=request;
        try{
          let blob;
          try{
            blob=await encodeDownload(result,format,quality);
          }catch(error){
            if(!result.png||format==='png')throw error;
            if(generation!==state.exportGeneration||result!==state.result)continue;
            // Keep a usable download when the browser's canvas cannot convert the PNG.
            format='png';
            blob=result.png;
            $('format').value=format;
            showDownloadFormat(format,result);
            status('Этот формат недоступен для такого размера. Готов PNG в полном размере.');
          }
          if(generation!==state.exportGeneration||result!==state.result)continue;
          state.exportUrl=URL.createObjectURL(blob);$('download').href=state.exportUrl;$('download').download=C.downloadName(result.name,result.config.scale,format);$('download').setAttribute('aria-disabled','false');$('export-size').textContent=`${size(blob.size)} · ${result.width} × ${result.height} пикселей`;
        }catch(error){if(generation===state.exportGeneration){$('export-size').textContent=error.message;status(error.message,true);}}
      }}finally{exportTask=null;}
    });
    return exportTask;
  }
  async function finish(message,job,config,name){
    if(job!==state.job)return;
    let resultCanvas;
    try{
      const expected=C.outputSize(state.source.width,state.source.height,config.scale);
      const {width,height,png,previewWidth,previewHeight}=message;
      const packed=png instanceof Blob&&png.type==='image/png'&&png.size>0;
      const canvasWidth=packed?previewWidth:width;
      const canvasHeight=packed?previewHeight:height;
      const pixels=packed?message.previewPixels:message.pixels;
      if(width!==expected.width||height!==expected.height||
         !Number.isInteger(canvasWidth)||!Number.isInteger(canvasHeight)||canvasWidth<1||canvasHeight<1||
         (packed&&(canvasWidth>2048||canvasHeight>2048||canvasWidth*canvasHeight>2_000_000))||
         !(pixels instanceof ArrayBuffer)||pixels.byteLength!==canvasWidth*canvasHeight*4){
        throw Error('ИИ вернул некорректный результат. Попробуйте ещё раз.');
      }
      // Release the large WASM heap before encoding the lightweight preview on phones.
      if(packed&&memoryConstrained)releaseWorker();
      resultCanvas=document.createElement('canvas');
      resultCanvas.width=canvasWidth;
      resultCanvas.height=canvasHeight;
      const context=resultCanvas.getContext('2d');
      if(!context)throw Error('Недостаточно памяти для предпросмотра. Попробуйте фото поменьше.');
      context.putImageData(new ImageData(new Uint8ClampedArray(pixels),canvasWidth,canvasHeight),0,0);
      const blob=await canvasBlob(resultCanvas,'image/png');
      if(job!==state.job){resultCanvas.width=resultCanvas.height=1;return;}
      if(!blob)throw Error('Недостаточно памяти для предпросмотра. Попробуйте фото поменьше.');
      clearResult();
      state.result={canvas:packed?null:resultCanvas,width,height,config,name};
      if(packed){
        resultCanvas.width=resultCanvas.height=1;
        Object.assign(state.result,{png,previewWidth,pngOnly:memoryConstrained});
      }
      state.resultUrl=URL.createObjectURL(blob);
      $('result-image').src=state.resultUrl;
      state.view='compare';
      $('split').value='50';
      const seconds=Math.round((performance.now()-state.started)/1000);clearWatchdog();state.busy=false;status(`${seconds?'Готово за '+seconds+' с.':'Готово менее чем за секунду.'} Сравни результат и скачай его ниже.`);render();await prepareDownload();
    }catch(error){if(resultCanvas&&state.result?.canvas!==resultCanvas)resultCanvas.width=resultCanvas.height=1;failJob(error.message,job);}
  }
  function failJob(message,job){if(job!==state.job)return;state.job++;stopWorker();state.busy=false;status(message||'Не удалось обработать фото. Попробуйте меньший размер или скачайте приложение для компьютера.',true);render();}
  async function startWorker(job){
    if(typeof Worker!=='function'||typeof WebAssembly!=='object'){
      throw Error('Этот браузер не поддерживает локальный ИИ. Обновите браузер или скачайте приложение для компьютера.');
    }
    const controller=new AbortController();
    state.fetchAbort=controller;
    const base=new URL('./',document.baseURI).href;
    try{
      const response=await fetch(new URL('engine-worker.js',base),{credentials:'omit',signal:controller.signal});
      if(!response.ok)throw Error('Файлы приложения недоступны. Откройте приложение заново через сайт.');
      const code=await response.text();
      if(job!==state.job)return null;
      state.workerUrl=URL.createObjectURL(new Blob(['self.ASSET_BASE='+JSON.stringify(base)+';\n',code],{type:'text/javascript'}));
      state.worker=new Worker(state.workerUrl);
      return state.worker;
    }finally{
      if(state.fetchAbort===controller)state.fetchAbort=null;
    }
  }
  async function verifyModel(file){
    if(!window.crypto?.subtle)throw Error('Открой приложение по HTTPS для проверки файла модели.');
    if(file.size!==modelSize)throw Error('Файл отличается от нужной версии модели Real-ESRGAN.');
    const bytes=await file.arrayBuffer();
    const digest=await window.crypto.subtle.digest('SHA-256',bytes);
    const checksum=Array.from(new Uint8Array(digest),byte=>byte.toString(16).padStart(2,'0')).join('');
    if(checksum!==modelSha256)throw Error('Контрольная сумма модели не совпала. Проверь версию файла.');
    return bytes;
  }
  function connectModel(file,confirmation){
    state.model=file;
    $('model-setup').hidden=true;
    status(confirmation+(state.source?' Можно улучшить фото.':' Открой фото, чтобы начать.'));
    render();
  }
  async function accessModelCache(bytes){
    const database=await new Promise((resolve,reject)=>{
      const request=indexedDB.open('shurapovert-models',1);
      request.onupgradeneeded=()=>request.result.createObjectStore('models');
      request.onsuccess=()=>resolve(request.result);
      request.onerror=()=>reject(request.error);
    });
    try{
      return await new Promise((resolve,reject)=>{
        const transaction=database.transaction('models', bytes?'readwrite':'readonly');
        const store=transaction.objectStore('models');
        const request=bytes?store.put(bytes,modelSha256):store.get(modelSha256);
        transaction.oncomplete=()=>resolve(request.result);
        transaction.onabort=()=>reject(transaction.error);
        transaction.onerror=()=>reject(transaction.error);
      });
    }finally{
      database.close();
    }
  }
  async function restoreModel(){
    try{
      const bytes=await accessModelCache();
      if(!(bytes instanceof ArrayBuffer))return;
      const file=new Blob([bytes]);
      await verifyModel(file);
      if(!state.model&&!$('choose-model').disabled)connectModel(file,'Модель подключена из хранилища браузера.');
    }catch{
      // Private browsing and the portal sandbox may deny storage.
    }
  }
  async function selectModel(event){
    const input=event.currentTarget,file=input.files?.[0];
    input.value='';
    if(!file)return;
    await configureModel(async()=>file);
  }
  async function selectCheckpoints(event){
    const input=event.currentTarget,files=Array.from(input.files||[]);
    input.value='';
    if(!files.length)return;
    await configureModel(async()=>{
      const {model,next}=await window.CheckpointModel.add(files);
      if(next)$('model-status').textContent='Осталось выбрать '+next;
      return model;
    });
  }
  async function configureModel(load){
    const controls=[$('choose-model'),$('choose-checkpoints')];
    const message=$('model-status');
    controls.forEach(control=>{control.disabled=true;});
    message.textContent='Проверяю модель…';
    try{
      const file=await load();
      if(!file)return;
      const bytes=await verifyModel(file);
      const model=new Blob([bytes]);
      let confirmation='Модель подключена на время работы в этой вкладке.';
      try{
        await accessModelCache(bytes);
        confirmation='Модель проверена и сохранена в браузере.';
      }catch{
        // The verified file still works for this page when storage is unavailable.
      }
      connectModel(model,confirmation);
    }catch(error){
      message.textContent=error.message;
    }finally{
      controls.forEach(control=>{control.disabled=false;});
    }
  }
  async function run(){
    if(state.busy||state.opening||!state.source||!state.model)return;
    const problem=limitError();
    if(problem){status(problem,true);return;}
    const job=++state.job,config=settings(),source=state.source;
    state.busy=true;
    state.started=performance.now();
    $('progress').value=0;
    $('progress-text').textContent=state.worker?'Подготовка фото…':'Загружаю движок ИИ…';
    $('elapsed').textContent='0:00';
    status('Держи эту вкладку открытой. Скорость зависит от твоего устройства.');
    render();
    let lastMessage=state.started;
    let stage='loading';
    state.timer=setInterval(()=>{
      const elapsed=Math.floor((performance.now()-state.started)/1000);
      $('elapsed').textContent=`${Math.floor(elapsed/60)}:${String(elapsed%60).padStart(2,'0')}`;
      if(performance.now()-lastMessage<=120000)return;
      const message=stage==='loading'
        ? 'Загрузка ИИ не отвечает. Проверьте соединение и повторите.'
        : 'Обработка слишком долго не отвечает. Попробуйте снова с фото поменьше.';
      failJob(message,job);
    },1000);
    try{
      const worker=state.worker || await startWorker(job);
      if(!worker||job!==state.job)return;
      worker.onmessage=({data})=>{
        if(state.worker!==worker||!state.busy||job!==state.job||data.id!==String(job))return;
        lastMessage=performance.now();
        if(data.type==='progress'){
          if(Number.isFinite(data.value)){
            $('progress').value=Math.max($('progress').value,Math.min(1,data.value));
            if(data.value>=.1)stage='processing';
          }
          $('progress-text').textContent=String(data.stage||'Обработка…');
        }else if(data.type==='done'){
          worker.onmessage=null;
          $('progress-text').textContent='Готовлю предпросмотр…';
          finish(data,job,config,source.name);
        }else if(data.type==='error'){
          failJob(data.message||data.error||'ИИ не смог обработать фото. Попробуйте меньший размер.',job);
        }
      };
      const workerFailure=message=>{
        if(state.worker!==worker||job!==state.job)return;
        if(state.busy)failJob(message,job);
        else stopWorker();
      };
      worker.onerror=event=>{
        event.preventDefault();
        workerFailure('Ошибка локального ИИ. Попробуйте запустить обработку ещё раз.');
      };
      worker.onmessageerror=()=>workerFailure('Не удалось получить результат ИИ.');
      const output=C.outputSize(source.width,source.height,config.scale);
      const portableOutput=memoryConstrained&&output.width*output.height>8_000_000;
      const pixels=source.canvas.getContext('2d',{willReadFrequently:true}).getImageData(0,0,source.width,source.height).data;
      worker.postMessage({type:'run',id:String(job),pixels:pixels.buffer,width:source.width,height:source.height,...config,portableOutput,model:state.model},[pixels.buffer]);
    }catch(error){
      if(job===state.job&&error.name!=='AbortError')failJob(error.message,job);
    }
  }
  $('open').addEventListener('click',()=>$('file-input').click());$('replace').addEventListener('click',()=>$('file-input').click());$('file-input').addEventListener('change',event=>{const file=event.target.files?.[0];event.target.value='';openFile(file);});$('demo').addEventListener('click',demo);$('run').addEventListener('click',run);$('cancel').addEventListener('click',()=>cancel());
  $('choose-model').addEventListener('click',()=>$('model-input').click());
  $('model-input').addEventListener('change',selectModel);
  $('choose-checkpoints').addEventListener('click',()=>$('checkpoint-input').click());
  $('checkpoint-input').addEventListener('change',selectCheckpoints);
  $('paste-empty').addEventListener('click',pasteFromClipboard);$('paste-again').addEventListener('click',pasteFromClipboard);$('paste-close').addEventListener('click',closePastePanel);window.addEventListener('paste',handleClipboardPaste);
  $('paste-target').addEventListener('input',()=>{$('paste-target').textContent='';});$('paste-target').addEventListener('keydown',event=>{if(event.key==='Escape'){event.preventDefault();closePastePanel();}});
  document.querySelectorAll('[data-scale]').forEach(button=>button.addEventListener('click',()=>{$('scale').value=button.dataset.scale;document.querySelectorAll('[data-scale]').forEach(b=>b.setAttribute('aria-pressed',String(b===button)));settingsChanged();}));
  for(const id of ['denoise','sharpness','saturation'])$(id).addEventListener('input',()=>{$(id+'-value').textContent=$(id).value+(id==='saturation'?'%':'');settingsChanged();});
  document.querySelectorAll('button[data-view]').forEach(button=>button.addEventListener('click',()=>{if(splitPointer!==null)endSplitDrag({pointerId:splitPointer});state.view=button.dataset.view;updateView();}));$('split').addEventListener('input',()=>setSplit($('split').value));window.addEventListener('resize',updateView);
  document.querySelectorAll('[data-preview-zoom]').forEach(button=>button.addEventListener('click',()=>setPreviewZoom(button.dataset.previewZoom)));
  $('compare-handle').addEventListener('pointerdown',startSplitDrag);$('compare-handle').addEventListener('pointermove',moveSplitDrag);for(const event of ['pointerup','pointercancel','lostpointercapture'])$('compare-handle').addEventListener(event,endSplitDrag);$('compare-handle').addEventListener('keydown',handleSplitKey);
  $('format').addEventListener('change',prepareDownload);let qualityTimer;$('quality').addEventListener('input',()=>{$('quality-value').textContent=$('quality').value+'%';clearTimeout(qualityTimer);qualityTimer=setTimeout(prepareDownload,160);});
  $('download').addEventListener('click',event=>{if(!state.exportUrl){event.preventDefault();return;}status('Скачивание началось. Готовый файл сохраняется на твоём устройстве.');});
  let dragDepth=0;const drop=$('drop-zone');for(const type of ['dragenter','dragover'])drop.addEventListener(type,event=>{event.preventDefault();if(type==='dragenter')dragDepth++;$('drop-overlay').hidden=false;});drop.addEventListener('dragleave',event=>{event.preventDefault();if(--dragDepth<=0){dragDepth=0;$('drop-overlay').hidden=true;}});drop.addEventListener('drop',event=>{event.preventDefault();dragDepth=0;$('drop-overlay').hidden=true;if(event.dataTransfer.files.length!==1){status('Выберите одно изображение за раз.',true);return;}openFile(event.dataTransfer.files[0]);});window.addEventListener('dragover',event=>event.preventDefault());window.addEventListener('drop',event=>event.preventDefault());
  window.addEventListener('beforeunload',event=>{if(state.busy){event.preventDefault();event.returnValue='';}});window.addEventListener('pagehide',()=>{state.revision++;state.opening=false;closePastePanel();if(state.busy)cancel('Обработка остановлена при уходе со страницы. Можно запустить её снова.');else stopWorker();});
  render();
  restoreModel();
})();

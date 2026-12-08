(function(root){
  'use strict';
  const MAX_FILE_BYTES=30*1024*1024,MAX_INPUT_PIXELS=4_000_000;
  function imageHeader(buffer){
    const b=new Uint8Array(buffer),v=new DataView(buffer),is=(at,bytes)=>bytes.every((n,i)=>b[at+i]===n);
    if(b.length>=24&&is(0,[137,80,78,71,13,10,26,10])&&is(12,[73,72,68,82]))return {type:'image/png',width:v.getUint32(16),height:v.getUint32(20)};
    if(b.length>=12&&is(0,[82,73,70,70])&&is(8,[87,69,66,80])){
      for(let p=12;p+8<=b.length;){const size=v.getUint32(p+4,true),data=p+8;
        if(is(p,[86,80,56,88])&&size>=10&&data+10<=b.length){if(b[data]&2)throw Error('Анимированный WebP не поддерживается. Выберите обычное фото.');return {type:'image/webp',width:1+b[data+4]+(b[data+5]<<8)+(b[data+6]<<16),height:1+b[data+7]+(b[data+8]<<8)+(b[data+9]<<16)};}
        if(is(p,[86,80,56,76])&&size>=5&&data+5<=b.length&&b[data]===47)return {type:'image/webp',width:1+(b[data+1]|((b[data+2]&63)<<8)),height:1+((b[data+2]>>6)|(b[data+3]<<2)|((b[data+4]&15)<<10))};
        if(is(p,[86,80,56,32])&&size>=10&&data+10<=b.length&&is(data+3,[157,1,42]))return {type:'image/webp',width:v.getUint16(data+6,true)&16383,height:v.getUint16(data+8,true)&16383};
        if(size>b.length-data)break;p=data+size+(size&1);
      }
    }
    if(b.length>=4&&is(0,[255,216])){
      let p=2;
      while(p+3<b.length){if(b[p++]!==255)break;while(b[p]===255)p++;const marker=b[p++];if(marker===217||marker===218)break;if(marker===1||(marker>=208&&marker<=215))continue;if(p+2>b.length)break;const n=v.getUint16(p);if(n<2||p+n>b.length)break;
        if([192,193,194,195,197,198,199,201,202,203,205,206,207].includes(marker)&&n>=8)return {type:'image/jpeg',width:v.getUint16(p+5),height:v.getUint16(p+3)};p+=n;
      }
    }
    throw Error('Не удалось прочитать изображение. Поддерживаются обычные PNG, JPEG и WebP.');
  }
  function validateImage(info){if(!Number.isSafeInteger(info.width)||!Number.isSafeInteger(info.height)||info.width<1||info.height<1)throw Error('Некорректный размер изображения.');if(info.width*info.height>MAX_INPUT_PIXELS||Math.max(info.width,info.height)>8192)throw Error('Для онлайн-версии нужно фото до 4 Мп и до 8192 пикселей по стороне. Для больших фото скачайте приложение.');return info;}
  function outputSize(w,h,scale){
    if(![2,4].includes(scale)||!Number.isInteger(w)||!Number.isInteger(h)||w<1||h<1){
      throw Error('Некорректный размер результата.');
    }
    const width=w*scale,height=h*scale;
    if(width*height>32_000_000||width>8192||height>8192){
      throw Error('Лимит результата — 32 Мп и 8192 пикселя по стороне. Выберите 2× или откройте фото поменьше.');
    }
    return {width,height};
  }
  function downloadName(name,scale,format){const stem=String(name||'Фото').replace(/\.[^.]*$/,'').replace(/[\x00-\x1f\x7f/\\:*?"<>|]/g,'_').slice(0,120)||'Фото';return `${stem}-${scale}x.${({png:'png',jpeg:'jpg',webp:'webp'})[format]||'png'}`;}
  const api={MAX_FILE_BYTES,MAX_INPUT_PIXELS,imageHeader,validateImage,outputSize,downloadName};if(typeof module==='object'&&module.exports)module.exports=api;else root.UpscalerCore=api;
})(typeof window==='object'?window:globalThis);

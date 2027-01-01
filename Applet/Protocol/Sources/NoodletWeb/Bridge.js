// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

(() => {
  const send = body => window.webkit.messageHandlers.noodle.postMessage(typeof noodleToken == 'string' ? {...body, token: noodleToken} : body);
  const failure = error => String(error) + (error?.stack ? '\n' + error.stack : '');
  const text = value => { try { return value instanceof Error ? failure(value) : typeof value === 'string' ? value : JSON.stringify(value) ?? String(value); } catch { return String(value); } };
  for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
    const original = console[level].bind(console);
    console[level] = (...args) => { original(...args); send({operation:'log', level, text:args.map(text).join(' ')}).catch(()=>{}); };
  }
  window.addEventListener('error', e => send({operation:'log',level:'error',text:`${e.message} at ${e.filename}:${e.lineno}:${e.colno}\n${e.error?.stack || ''}`}).catch(()=>{}));
  window.addEventListener('unhandledrejection', e => send({operation:'log',level:'unhandledrejection',text:failure(e.reason)}).catch(()=>{}));
  // WebKit can redact cross-origin timer errors to "Script error". Capture the
  // actual exception at the callback boundary, then preserve normal propagation.
  for (const name of ['setTimeout', 'setInterval', 'requestAnimationFrame']) {
    const original = window[name].bind(window);
    window[name] = (callback, ...args) => original(typeof callback === 'function' ? function(...values) {
      try { return callback.apply(this, values); }
      catch (error) { send({operation:'log',level:'error',text:failure(error)}).catch(()=>{}); throw error; }
    } : callback, ...args);
  }
  document.addEventListener('pointerdown', event => {
    if (!event.isTrusted || event.button !== 0 || !(event.target instanceof Element)) return;
    if (event.target.closest('button,a,input,textarea,select,label,[role="button"],[contenteditable="true"]')) return;
    // A Mac window with its title bar hidden still drags by the strip it would fill, except where
    // the page shows something to click.
    let drags = event.clientY < (window.__noodletDragStrip ?? 0) && getComputedStyle(event.target).cursor !== 'pointer';
    for (let element = event.target; element; element = element.parentElement) {
      const region = getComputedStyle(element).getPropertyValue('--' + scriptName + '-app-region').trim();
      if (region === 'no-drag') return;
      if (region === 'drag') { drags = true; break; }
    }
    if (!drags) return;
    event.preventDefault();
    send({operation:'dragWindow'}).catch(error=>console.warn('Window drag failed:', String(error)));
  }, {capture:true});
  const browserFetch = window.fetch.bind(window);
  const nativeFetch = async (input, init) => {
    const request = new Request(input, init);
    if (features.includes('browser-fetch') || !/^https?:$/.test(new URL(request.url).protocol)) return browserFetch(request);
    if (request.signal.aborted) throw new DOMException('Request aborted', 'AbortError');
    const id = crypto.randomUUID();
    const bytes = request.body ? new Uint8Array(await request.arrayBuffer()) : null;
    if (bytes && bytes.length > 16 * 1048576) throw new RangeError('Request body exceeds 16 MiB');
    let encoded = null;
    if (bytes) {
      let binary = '';
      for (let i = 0; i < bytes.length; i += 32768) binary += String.fromCharCode(...bytes.subarray(i, i + 32768));
      encoded = btoa(binary);
    }
    if (request.signal.aborted) throw new DOMException('Request aborted', 'AbortError');
    const abort = () => send({operation:'cancelFetch', id}).catch(()=>{});
    request.signal.addEventListener('abort', abort, {once:true});
    try {
      const reply = await send({operation:'fetch', id, url:request.url, method:request.method,
        headers:Object.fromEntries(request.headers), body:encoded, redirect:request.redirect, cache:request.cache});
      if (request.signal.aborted) throw new DOMException('Request aborted', 'AbortError');
      const body = (await browserFetch(reply.body)).body;
      const response = new Response(request.method === 'HEAD' || [204,205,304].includes(reply.status) ? null : body,
        {status:reply.status, headers:reply.headers});
      Object.defineProperties(response, {url:{value:reply.url},redirected:{value:reply.redirected}});
      return response;
    } catch(error) {
      if (request.signal.aborted) throw new DOMException('Request aborted', 'AbortError');
      throw new TypeError(String(error));
    } finally { request.signal.removeEventListener('abort', abort); }
  };
  window.fetch = nativeFetch;
  // Data files are bytes: a string, Blob, ArrayBuffer or typed array goes over the bridge as base64.
  const STORAGE = 'storage/';
  const key = key => STORAGE + encodeURIComponent(String(key)) + '.json';
  const encode = async data => {
    const bytes = new Uint8Array(await (data instanceof Blob ? data : new Blob([data])).arrayBuffer());
    let binary = '';
    for (let i = 0; i < bytes.length; i += 32768) binary += String.fromCharCode(...bytes.subarray(i, i + 32768));
    return btoa(binary);
  };
  const decode = encoded => Uint8Array.from(atob(encoded), c => c.charCodeAt(0));
  const stores = personal => {
    const readBytes = async path => { const value = await send({operation:personal ? 'personalRead' : 'read', path}); return value === null ? null : decode(value); };
    const writeBytes = async (path, data) => send({operation:personal ? 'personalWrite' : 'write', path, data:await encode(data)});
    const list = prefix => send({operation:personal ? 'personalList' : 'list', path:prefix});
    return Object.freeze({
      data:Object.freeze({
        read:async path => { const bytes = await readBytes(path); return bytes === null ? null : new Blob([bytes]); },
        write:writeBytes,
        // What noodle.storage keeps is its own, so a listing of data files leaves it out.
        list:async (prefix = '') => (await list(String(prefix))).filter(entry => !entry.path.startsWith(STORAGE)),
        // Only a Mac that keeps the data has a Finder to show it in; elsewhere this changes nothing.
        ...(!personal && {reveal:async path => features.includes('reveal') ? send({operation:'reveal', path:String(path)}) : false})
      }),
      storage:Object.freeze({
        get:async name => { const bytes = await readBytes(key(name)); return bytes === null ? null : JSON.parse(new TextDecoder().decode(bytes)); },
        // JSON has no undefined: kept as text it could never be read back.
        set:(name, value) => writeBytes(key(name), JSON.stringify(value) ?? 'null'),
        list:async () => (await list(STORAGE)).map(entry => entry.path.slice(STORAGE.length))
          .filter(name => name.endsWith('.json') && !name.includes('/')).map(name => decodeURIComponent(name.slice(0, -5)))
      }),
    });
  };
  // navigator.vibrate must answer synchronously. A true result means submitted. The host
  // checks its switch, the foreground player and a shared time budget before playing.
  const feedback = body => {
    if (!features.includes('haptics') || (document.hidden && !body.stop)) return false;
    try {
      send({operation:'haptics', ...body}).catch(()=>{});
      return true;
    } catch { return false; }
  };
  const haptics = Object.freeze({
    tap:tap => typeof tap === 'string' && feedback({tap}),
    pattern:pattern => Array.isArray(pattern) && pattern.length <= 8 && feedback({pattern}),
    stop:() => feedback({stop:true})
  });
  if (typeof navigator.vibrate !== 'function') {
    Object.defineProperty(navigator, 'vibrate', {configurable:true, writable:true, value:value => {
      const vibrate = Array.isArray(value) ? value : [value];
      if (vibrate.length > 16 || !vibrate.every(n => Number.isFinite(n) && n >= 0)) return false;
      return vibrate.some((n,i) => !(i % 2) && n > 0) ? feedback({vibrate}) : haptics.stop();
    }});
  }
  document.addEventListener('visibilitychange', () => { if (document.hidden) haptics.stop(); });
  window.addEventListener('pagehide', haptics.stop);
  Object.defineProperty(window, scriptName, {value:Object.freeze({
    version:1,
    features:Object.freeze([...features]),
    fetch:nativeFetch,
    haptics,
    ...stores(false),
    ...(features.includes('personal') ? {personal:stores(true)} : {}),
    secrets:Object.freeze({get:name=>send({operation:'secret',action:'get',name}),set:(name,value)=>send({operation:'secret',action:'set',name,value}),delete:name=>send({operation:'secret',action:'delete',name}),names:()=>send({operation:'secret',action:'names'})}),
    // Only a Mac has a menu bar; elsewhere this changes nothing.
    menu:Object.freeze({set:async (id, {title, checked, enabled} = {}) => features.includes('menu') ? send({operation:'menu',id,title,checked,enabled}) : false}),
    window:Object.freeze(Object.fromEntries(['close','minimize','zoom','toggleFullScreen','mini','expand'].map(action=>[action,()=>send({operation:'window',action})])))
  }), writable:false});
  // What the system shows as playing is the noodlet, by its name and icon, until the page sets details of its own.
  const media = navigator.mediaSession;
  let shown, noodlet;
  const playing = async ({target}) => {
    // Sound effects are too short for the system to show.
    const own = () => media.metadata && media.metadata !== shown;
    if (!(target instanceof HTMLMediaElement) || !(target.duration > 5) || own()) return;
    noodlet ??= send({operation:'nowPlaying'}).catch(() => null);
    const about = await noodlet;
    if (!about || own()) return;
    const title = document.title || about.title;
    media.metadata = new MediaMetadata({title, artist:title === about.title ? '' : about.title, artwork:about.artwork ? [{src:about.artwork, sizes:'512x512', type:'image/png'}] : []});
    shown = media.metadata;
  };
  if (media) {
    document.addEventListener('playing', playing, true);
    // One that is not in the document, as new Audio() makes, tells only itself.
    const play = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function (...args) { this.addEventListener('playing', playing); return play.apply(this, args); };
  }
  const targetAttribute = 'data-' + location.hostname + '-id';
  window.__noodletControl = async r => {
    if(r.operation==='step') return await window.__noodletAnimation.step(r.frames ?? 1);
    const rect = e => {const b=e.getBoundingClientRect();return {x:b.x,y:b.y,width:b.width,height:b.height};};
    if(r.operation==='inspect') return {title:document.title,url:location.href,rendering:window.__noodletAnimation.state(),viewport:{width:innerWidth,height:innerHeight},text:document.body?.innerText.slice(0,20000),elements:[...document.querySelectorAll('button,input,textarea,select,a,[role],[contenteditable],canvas')].slice(0,500).map((e,i)=>{e.setAttribute(targetAttribute,String(i));return {target:`[${targetAttribute}="${i}"]`,tag:e.tagName,role:e.getAttribute('role'),name:e.getAttribute('aria-label')||e.getAttribute('placeholder')||e.innerText?.slice(0,160),value:e.value,disabled:!!e.disabled,rect:rect(e)};})};
    const e = r.target ? document.querySelector(r.target) : (r.x!==undefined && r.y!==undefined ? document.elementFromPoint(r.x,r.y) : document.activeElement);
    if(!e) throw Error('No element matches the target. Inspect the current page first.');
    const b=e.getBoundingClientRect(), x=r.x??b.x+b.width/2,y=r.y??b.y+b.height/2;
    const mouse=(type,x,y,buttons=0)=>e.dispatchEvent(new MouseEvent(type,{bubbles:true,cancelable:true,clientX:x,clientY:y,button:0,buttons}));
    const pointer=(type,x,y,buttons=0)=>e.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,clientX:x,clientY:y,button:0,buttons,pointerId:1,pointerType:'mouse',isPrimary:true}));
    if(r.operation==='click') { e.focus();pointer('pointerdown',x,y,1);mouse('mousedown',x,y,1);pointer('pointerup',x,y);mouse('mouseup',x,y); if(typeof e.click==='function')e.click();else mouse('click',x,y); }
    else if(r.operation==='type') { e.focus();if('value' in e){const setter=Object.getOwnPropertyDescriptor(e instanceof HTMLTextAreaElement?HTMLTextAreaElement.prototype:HTMLInputElement.prototype,'value')?.set;if(setter)setter.call(e,r.text??'');else e.value=r.text??'';}else if(e.isContentEditable)e.textContent=r.text??'';else throw Error('Target is not editable.');e.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertText',data:r.text??''}));e.dispatchEvent(new Event('change',{bubbles:true})); }
    else if(r.operation==='key') {e.focus();const key=r.text??'Enter';e.dispatchEvent(new KeyboardEvent('keydown',{key,code:key,bubbles:true}));e.dispatchEvent(new KeyboardEvent('keyup',{key,code:key,bubbles:true}));}
    else if(r.operation==='scroll') { const target=r.target?e:window;target.scrollBy({left:r.toX??0,top:r.toY??300,behavior:'instant'}); }
    else if(r.operation==='drag') {pointer('pointerdown',x,y,1);mouse('mousedown',x,y,1);for(let i=1;i<=12;i++){const px=x+((r.toX??x)-x)*i/12,py=y+((r.toY??y)-y)*i/12;pointer('pointermove',px,py,1);mouse('mousemove',px,py,1);}pointer('pointerup',r.toX??x,r.toY??y);mouse('mouseup',r.toX??x,r.toY??y);}
    else throw Error('Unsupported web operation: '+r.operation);
    return {ok:true,synthetic:true};
  };
})();

(() => {
  'use strict'
  const $ = (selector, root = document) => root.querySelector(selector)
  const $$ = (selector, root = document) => Array.from(root.querySelectorAll(selector))
  const reduced = matchMedia('(prefers-reduced-motion: reduce)')
  const bar = $('.bar')
  const menu = $('.menu')
  const content = {
    quick: ['速记小窗', '移动指针展开速记工具。选中文字后，可以直接问助手。'],
    switcher: ['工具菜单', '按住左上角的「萌生」，滑到要用的工具再松手。也可以点开菜单后选择。'],
    insert: ['插入素材', '在光标处插入剪贴板、提示词或灵感中的文字。'],
    inspiration: ['速记大窗', '拉动底部手柄，给长一点的想法多留些空间。'],
    library: ['灵感库', '浏览分类和原文，从一条笔记继续编辑或交给助手。'],
    clipboard: ['剪贴板', '回看文字、链接、色值和图片。可随时暂停记录。'],
    shelf: ['中转站', '临时收好文件，之后拖走使用。文件保留在原来的位置。'],
    prompts: ['提示词', '把常用的指令单独收好，下次直接取用。'],
    search: ['全局搜索', '找内容、开工具，也能直接前往某一项设置。'],
    assistant: ['助手对话', '试着把灵感说给助手听。使用时请先配置自己的模型。'],
    plan: ['确认计划', '看清目标和使用范围，确认哪些资料可以交给助手。'],
    tasks: ['任务与提醒', '从等待确认到查看结果，随时回来继续。'],
    mirror: ['镜子', 'AI 人物模拟大窗取景。网页不会调用相机或麦克风。'],
    extensions: ['提醒与联动', '按需要选择联动。部分系统和第三方事件需单独配置。']
  }
  const keys = Object.keys(content)
  const updated = new Set(['quick','inspiration','insert','stage','tools'])
  const urlFor = (key, tone) => {
    const folder = key === 'switcher' ? '1.3.2' : updated.has(key) ? '1.3.1' : '1.3.0'
    return 'assets/'+folder+'/'+tone+'-'+key+(key === 'mirror' ? '.webp' : '.png')
  }
  const setPressed = (nodes, on) => nodes.forEach(el => el.setAttribute('aria-pressed', String(on(el))))
  function motion(el, frames, duration = 310) {
    if (reduced.matches || !el.animate) return
    el.getAnimations().filter(a => a.id === 'bloom').forEach(a => a.cancel())
    el.animate(frames, { id:'bloom', duration, easing:'cubic-bezier(.25,.86,.25,1)' })
  }

  // Keep the previous image until its successor has decoded. A late response
  // must never replace a more recent selection, even on a slow connection.
  const versions = new WeakMap()
  async function showImage(img, key, tone, ready) {
    const version = (versions.get(img) || 0) + 1
    versions.set(img, version)
    const url = urlFor(key, tone)
    const parent = img.parentElement
    parent.classList.remove('failed')
    if (img.getAttribute('src') === url && img.naturalWidth) {
      parent.removeAttribute('aria-busy')
      ready?.()
      return
    }
    parent.setAttribute('aria-busy','true')
    const next = new Image()
    next.src = url
    try { await next.decode() } catch {
      if (versions.get(img) === version) {
        parent.removeAttribute('aria-busy')
        parent.classList.add('failed')
      }
      return
    }
    if (versions.get(img) !== version) return
    img.src = url
    img.alt = '萌生 1.3.2 · ' + content[key][0] + (tone === 'light' ? ' · 浅色' : ' · 深色')
    img.dataset.screen = key
    parent.removeAttribute('aria-busy')
    ready?.()
    motion(img === hero ? sheet : img, [{opacity:.65,translate:'0 -4px'},{opacity:1,translate:'0 0'}])
  }

  function setMenu(open) {
    bar.classList.toggle('expanded',open)
    menu.setAttribute('aria-expanded', String(open))
    menu.setAttribute('aria-label',open ? '收起导航' : '展开导航')
  }
  menu.addEventListener('click', () => setMenu(!bar.classList.contains('expanded')))
  document.addEventListener('click', e => {
    if (!menu.contains(e.target)) setMenu(false)
    if (!demo.contains(e.target) && demo.dataset.mode==='pull') setMode('closed')
  })
  bar.addEventListener('focusout',e=>{if (e.relatedTarget && !bar.contains(e.relatedTarget)) setMenu(false)})
  const onScroll = () => bar.classList.toggle('stuck',scrollY>8)
  onScroll()
  window.addEventListener('scroll',onScroll,{passive:true})
  matchMedia('(max-width:720px)').addEventListener('change',()=>setMenu(false))

  const demo = $('#demo')
  const display = $('.display',demo)
  const hero = $('.sheet img',demo)
  const trigger = $('#trigger')
  const pull = $('.pull')
  const targets = $$('[data-pull]')
  const tools = $$('[data-tool]')
  const theme = $('[data-theme]')
  let page = 'quick', tone = 'dark'
  let gesture = null, highlighted = 1
  let entrance
  const setMode = mode => {
    entrance?.cancel()
    demo.dataset.mode = mode
    trigger.setAttribute('aria-expanded',String(mode !== 'closed'))
    pull.hidden = mode !== 'pull'
    $('.sheet').inert = mode !== 'open'
    $('#demo-status').textContent = mode === 'closed' ? '面板已收起' : mode === 'pull' ? '选择快捷入口' : content[page][0]
  }
  function choose(key) {
    page = key
    setPressed(tools, el=>el.dataset.tool === page)
    setMode('open')
    showImage(hero,key,tone,()=>{
      demo.dataset.page = key
      showControls(key,tone)
    })
  }
  function toggle() {
    if (demo.dataset.mode === 'open') setMode('closed')
    else if (demo.dataset.mode === 'pull') choose(targets[highlighted].dataset.pull)
    else choose(page)
  }
  function mark(index) {
    highlighted = Math.max(0,Math.min(2,index))
    targets.forEach((el,n)=>el.classList.toggle('active',n===highlighted))
  }
  tools.forEach(el=>el.addEventListener('click',()=>choose(el.dataset.tool)))
  targets.forEach(el=>el.addEventListener('click',()=>choose(el.dataset.pull)))
  $('[data-theme]').addEventListener('click',()=>{
    tone = tone==='dark'?'light':'dark'
    theme.setAttribute('aria-label',tone==='dark'?'切换为浅色界面':'切换为深色界面')
    theme.setAttribute('aria-pressed',String(tone==='light'))
    choose(page)
  })
  trigger.addEventListener('click',e=>{ if (e.detail===0) toggle() })
  trigger.addEventListener('pointerdown', e => {
    if (!e.isPrimary || e.button !== 0 || gesture) return
    trigger.setPointerCapture(e.pointerId)
    gesture = {id:e.pointerId,x:e.clientX,y:e.clientY,before:demo.dataset.mode}
  })
  trigger.addEventListener('pointermove',e=>{
    if (!gesture || gesture.id!==e.pointerId) return
    if (e.clientY-gesture.y<9) {
      if (demo.dataset.mode==='pull') setMode(gesture.before)
      return
    }
    if (demo.dataset.mode!=='pull') setMode('pull')
    const rect = pull.getBoundingClientRect()
    mark(Math.floor((e.clientX - rect.left) * 3 / rect.width))
  })
  function cancel() {
    if (gesture) setMode(gesture.before)
    gesture = null
  }
  trigger.addEventListener('pointerup',e=>{
    if (!gesture || gesture.id!==e.pointerId) return
    const r = pull.getBoundingClientRect()
    if (demo.dataset.mode==='pull') {
      if (e.clientX<r.left-18 || e.clientX>r.right+18 || e.clientY>r.bottom+70) return cancel()
      choose(targets[highlighted].dataset.pull)
    } else if (Math.hypot(gesture.x-e.clientX,gesture.y-e.clientY)<14) toggle()
    gesture=null
  })
  trigger.addEventListener('lostpointercapture',cancel)
  trigger.addEventListener('pointercancel',cancel)
  trigger.addEventListener('keydown',e=>{
    if (e.key==='ArrowDown') {
      e.preventDefault()
      setMode('pull')
      mark(1)
      targets[1].focus({preventScroll:true})
    }
  })
  pull.addEventListener('keydown',e=>{
    if (!['ArrowLeft','ArrowRight'].includes(e.key)) return
    e.preventDefault()
    mark(highlighted + (e.key==='ArrowLeft' ? -1 : 1))
    targets[highlighted].focus({preventScroll:true})
  })
  targets.forEach((el,n)=>el.addEventListener('focus',()=>mark(n)))
  demo.addEventListener('focusout',e=>{
    if (!gesture && !demo.contains(e.relatedTarget) && demo.dataset.mode==='pull') setMode('closed')
  })
  document.addEventListener('keydown',e=>{
    if (e.key!=='Escape') return
    if (bar.classList.contains('expanded')) { setMenu(false); menu.focus() }
    if (demo.dataset.mode==='pull') { cancel(); setMode('closed'); trigger.focus({preventScroll:true}) }
  })
  display.addEventListener('pointermove',e=>{
    if (gesture || e.pointerType!=='mouse' || reduced.matches) return
    const box=display.getBoundingClientRect()
    display.style.setProperty('--panX', ((e.clientX-box.x)/box.width-.5)*-1.4+'%')
    display.style.setProperty('--panY', ((e.clientY-box.y)/box.height-.5)*-2.5+'%')
  },{passive:true})
  display.addEventListener('pointerleave',()=>{
    display.style.removeProperty('--panX')
    display.style.removeProperty('--panY')
  })
  // The bounds below come from the Mac views at 2×. One plane holds both
  // the visible artwork and the live buttons, including during a resize.
  const sheet = $('#hero-panel')
  let returnLabel
  function frame(element, box, width, height) {
    const [x,y,w,h] = box
    Object.assign(element.style, {
      left:x/width*100+'%', top:y/height*100+'%',
      width:w/width*100+'%', height:h/height*100+'%'
    })
  }
  function showControls(key, palette) {
    const previous = $('.controls',sheet)
    if (previous?.dataset.preview === key && previous.dataset.tone === palette) return
    const focused = document.activeElement
    const byKeyboard = previous?.contains(focused) && focused.matches(':focus-visible')
    if (byKeyboard && previous.dataset.preview === 'quick') returnLabel = focused.getAttribute('aria-label')
    const small = key === 'quick' || key === 'insert'
    const width = small ? 1112 : 1476, height = small ? 572 : 954
    sheet.classList.remove('rendered')
    sheet.classList.toggle('wide', !small)
    const plane = document.createElement('div')
    plane.className = 'controls'
    plane.dataset.preview = key
    plane.dataset.tone = palette
    function control(label, action, box) {
      const b = document.createElement('button')
      b.type = 'button'
      b.setAttribute('aria-label',label)
      b.addEventListener('click', action)
      if (box) {
        b.className = 'target'
        frame(b,box,width,height)
        plane.append(b)
      }
      return b
    }
    const preview = (key, label, box) => control('预览'+label,()=>choose(key),box)
    if (key !== 'quick') control('返回速记',()=>choose('quick'),[34,17,128,68])
    if (key !== 'search') preview('search','搜索',[width-256,17,68,68])
    control('收起演示面板',e=>{
      setMode('closed')
      if (!e.detail) trigger.focus({preventScroll:true})
    },[width-104,17,68,68])
    if (key === 'insert') {
      preview('clipboard','剪贴板',[62,444,172,72])
      preview('prompts','提示词库',[240,444,177,72])
      preview('library','灵感库',[423,444,141,72])
      control('关闭插入',()=>choose('quick'),[968,434,92,92])
    }
    if (key === 'quick') {
      preview('prompts','提示词库',[867,364,179,52])
      const views = [
        preview('library','灵感库'), preview('clipboard','剪贴板'),
        preview('shelf','中转站'), preview('insert','插入素材'),
        preview('assistant','助手'), preview('library','保存后的灵感库')
      ]
      // Each row is the same six SwiftUI labels at one point in the
      // opening motion. Button edges and label frames share that progress.
      const current = [1,0,0,0,0,1]
      let timer, animation, hovering = -1, focusing = -1, active = -1
      function layout() {
        let x = 60
        views.forEach((b,i) => {
          if (i === 4) x = 752
          const p = current[i]
          const w = i < 4 ? 100 + 96*p : 92 + 104*p
          frame(b,[x,434,w,92],width,height)
          b.style.setProperty('--row',Math.round(p*20)*5+'%')
          x += w + (i === 4 ? 20 : 0)
        })
      }
      function expand(index) {
        if (index === active || !plane.isConnected) return
        active = index
        cancelAnimationFrame(animation)
        const before = current.slice()
        const start = performance.now()
        function draw(now) {
          if (!plane.isConnected) return
          const t = reduced.matches ? 1 : Math.min(1,Math.max(0,(now-start)/245))
          const k = 1 - (1+4*t)*Math.pow(1-t,4)
          current.forEach((p,i) => {
            const selected = i < 4 ? (index >= 0 && index < 4 ? index : 0) : (index === 4 ? 4 : 5)
            current[i] = before[i] + (Number(i === selected) - before[i])*k
          })
          layout()
          if (t < 1) animation = requestAnimationFrame(draw)
        }
        draw(start)
      }
      function track() {
        clearTimeout(timer)
        if (!plane.classList.contains('enhanced')) return
        const next = focusing < 0 ? hovering : focusing
        if (reduced.matches || next === 5 || focusing >= 0) expand(next)
        else timer = setTimeout(()=>expand(next),next < 0 ? 65 : 42)
      }
      views.forEach((b,i) => {
        b.className = 'shortcut '+(i === 4 ? 'ask' : i === 5 ? 'save' : 'source')
        b.style.setProperty('--column',i*20+'%')
        b.addEventListener('pointerenter',e=>{if(e.pointerType!=='touch') {hovering=i;track()}})
        b.addEventListener('pointermove',e=>{
          if (e.pointerType==='mouse' && focusing >= 0 && (e.movementX || e.movementY)) {
            focusing = -1
            track()
          }
        })
        b.addEventListener('pointerleave',()=>{if(hovering===i) {hovering=-1;track()}})
        b.addEventListener('focus',()=>{if(b.matches(':focus-visible')) {focusing=i;track()}})
        b.addEventListener('blur',()=>{if(focusing===i) {focusing=-1;track()}})
        plane.append(b)
      })
      layout()
      // On a slow connection or a failed enhancement the full native still
      // remains usable at its measured rest positions.
      if (CSS.supports('width','1cqw') && 'decode' in Image.prototype) {
        const stage = new Image(), atlas = new Image()
        stage.src = urlFor('stage',palette)
        atlas.src = urlFor('tools',palette)
        Promise.all([stage.decode(),atlas.decode()]).then(()=>{
          if (!plane.isConnected) return
          plane.style.backgroundImage = 'url("'+stage.src+'")'
          plane.style.setProperty('--atlas','url("'+atlas.src+'")')
          plane.classList.add('enhanced')
          sheet.classList.add('rendered')
          track()
        }).catch(()=>{})
      }
    }
    if (previous) previous.replaceWith(plane)
    else sheet.append(plane)
    if (byKeyboard) {
      const origin = key === 'quick' && $$('button',plane).find(b=>b.getAttribute('aria-label') === returnLabel)
      const nextFocus = origin || plane.firstElementChild
      nextFocus.focus({preventScroll:true})
    }
  }
  showControls(page,tone)

  setMode('open')
  if(!reduced.matches) {
    entrance=$('.sheet').animate([
      {transform:'translateX(-50%) scale(.34,.07)',opacity:0},
      {transform:'translateX(-50%) scale(.61,.29)',opacity:1,offset:.26},
      {transform:'translateX(-50%) scale(1.01,1.014)',offset:.77},
      {transform:'translateX(-50%) scale(1)'}
    ],{duration:680,delay:280,easing:'cubic-bezier(.26,.55,.32,1)',fill:'backwards'})
  }

  const steps=$$('[data-step]')
  const surface=$('.surface')
  let step='library', workTone='light'
  function updateWork() {
    steps.forEach(el=>{
      const active=el.dataset.step===step
      el.setAttribute('aria-expanded',String(active))
      $('#'+el.getAttribute('aria-controls')).setAttribute('aria-hidden',String(!active))
    })
    setPressed($$('button[data-tone]',surface),el=>el.dataset.tone===workTone)
    showImage($('.work-image img'),step,workTone,()=>{
      surface.dataset.tone=workTone
      $('#stage-name').textContent=content[step][0]
    })
  }
  steps.forEach(el=>el.addEventListener('click',()=>{
    step=el.dataset.step
    updateWork()
  }))
  $$('button[data-tone]',surface).forEach(el=>el.addEventListener('click',()=>{
    workTone=el.dataset.tone
    updateWork()
  }))
  steps.forEach((el,n)=>$('#step-'+n).setAttribute('aria-hidden',String(n!==0)))

  const live=$('.live')
  const notices=$$('button[data-notice]')
  notices.forEach(el=>el.addEventListener('click',()=>{
    live.dataset.notice=el.dataset.notice
    setPressed(notices,item=>item===el)
    $$('[data-content]').forEach(box=>{box.hidden=box.dataset.content!==live.dataset.notice})
    motion($('.lens'),[{transform:'scale(.86,.84)'},{transform:'scale(1.018,1.035)',offset:.68},{transform:'scale(1)'}],480)
    motion($('.horizon'),[{opacity:.54},{opacity:1}],450)
    motion($('.notice-copy'),[{opacity:.2,translate:'0 6px'},{opacity:1,translate:'0 0'}])
  }))
  if ('IntersectionObserver' in window) {
    new IntersectionObserver(entries=>{
      live.classList.toggle('offscreen',!entries[0].isIntersecting)
    }).observe(live)
  }

  const gallery=$('#gallery')
  let slot=0, galleryTone='dark'
  let skipZoomUntil=0
  const zoom=$('.g-zoom')
  const zoomBox=$('.g-scroll')
  const zoomImage=$('img',zoom)
  function magnify(active, fx=.5, fy=.5) {
    $('.g-content').classList.toggle('magnified',active)
    zoom.setAttribute('aria-pressed',String(active))
    zoom.setAttribute('aria-label',active?'恢复完整画面':'放大细节')
    zoomBox.scrollLeft=active ? zoomBox.scrollWidth*fx-zoomBox.clientWidth/2 : 0
    zoomBox.scrollTop=active ? zoomBox.scrollHeight*fy-zoomBox.clientHeight/2 : 0
  }
  zoom.addEventListener('click',e=>{
    if (performance.now()<skipZoomUntil && e.detail) return
    if (zoom.getAttribute('aria-pressed')==='true') return magnify(false)
    if (!zoomImage.naturalWidth || zoom.getAttribute('aria-busy')) return
    zoom.style.setProperty('--logical',zoomImage.naturalWidth/2+'px')
    const r=zoomImage.getBoundingClientRect()
    if (!e.detail) return magnify(true)
    const scale=Math.min(r.width/zoomImage.naturalWidth,r.height/zoomImage.naturalHeight)
    const fx=.5+(e.clientX-r.left-r.width/2)/(scale*zoomImage.naturalWidth)
    const fy=.5+(e.clientY-r.top-r.height/2)/(scale*zoomImage.naturalHeight)
    magnify(true,fx,fy)
  })
  function slide(n) {
    magnify(false)
    slot=(n+keys.length)%keys.length
    const key=keys[slot]
    const title=content[key][0]
    $('#g-name').textContent=title
    $('#g-index').textContent=(slot+1)+' / '+keys.length
    $('#g-sub').textContent=content[key][1]
    setPressed($$('.g-nav button'),b=>b.dataset.key===key)
    setPressed($$('button[data-tone]',gallery),b=>b.dataset.tone===galleryTone)
    showImage($('.g-content img'),key,galleryTone)
  }
  keys.forEach((key,n)=>{
    const b=document.createElement('button')
    b.type='button'
    b.textContent=content[key][0]
    b.dataset.key=key
    b.addEventListener('click',()=>slide(n))
    $('.g-nav').append(b)
  })
  function openGallery(key,mode) {
    galleryTone=mode
    slide(keys.indexOf(key))
    gallery.showModal()
    $('[data-close]',gallery).focus({preventScroll:true})
  }
  $$('.open-gallery').forEach(el=>el.addEventListener('click',()=>{
    const show=el.dataset.start || step
    openGallery(show,show==='mirror'?'dark':workTone)
  }))
  $('.sheet').addEventListener('click',e=>{
    if (!e.target.closest('button')) openGallery(hero.dataset.screen,tone)
  })
  $$('button[data-tone]',gallery).forEach(el=>el.addEventListener('click',()=>{
    galleryTone=el.dataset.tone
    slide(slot)
  }))
  $$('[data-delta]').forEach(el=>el.addEventListener('click',()=>slide(slot+Number(el.dataset.delta))))
  gallery.addEventListener('keydown',e=>{
    if (['ArrowRight','ArrowLeft'].includes(e.key)) {
      e.preventDefault()
      slide(slot+(e.key==='ArrowRight'?1:-1))
    }
  })
  let swipe
  $('.g-content').addEventListener('pointerdown',e=>{
    if(e.isPrimary && zoom.getAttribute('aria-pressed')!=='true') swipe={x:e.clientX,y:e.clientY}
  })
  $('.g-content').addEventListener('pointercancel',()=>{swipe=null})
  $('.g-content').addEventListener('pointerup',e=>{
    if (!swipe || !e.isPrimary) return
    const dx=swipe.x-e.clientX, dy=swipe.y-e.clientY
    if (Math.abs(dx)>46 && Math.abs(dx)>Math.abs(dy)*1.3) {
      e.preventDefault()
      skipZoomUntil=performance.now()+340
      slide(slot+Math.sign(dx))
    }
    swipe=null
  })
  $('#contact').addEventListener('click',()=>$('#person').showModal())
  $$('dialog').forEach(dialog=>{
    $('[data-close]',dialog).addEventListener('click',()=>dialog.close())
    dialog.addEventListener('click',e=>{
      if(e.target!==dialog) return
      const r=dialog.getBoundingClientRect()
      if (e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom) dialog.close()
    })
  })
  const details=$$('.questions details')
  details.forEach(item=>item.addEventListener('toggle',()=>{
    if(item.open) details.forEach(other=>{ if(other!==item) other.open=false })
  }))
})()

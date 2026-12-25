(() => {
  document.documentElement.classList.add('js');
  const reduced=matchMedia('(prefers-reduced-motion: reduce)');
  const reveal=new IntersectionObserver(entries=>entries.forEach(entry=>{if(entry.isIntersecting){entry.target.classList.add('visible');reveal.unobserve(entry.target);}}),{threshold:.12});document.querySelectorAll('.reveal').forEach(el=>reveal.observe(el));
  // Continuous movement over the entire document; no section thresholds or early clamp.
  let frame=0;function light(){frame=0;const p=reduced.matches?0:Math.max(0,Math.min(1,scrollY/Math.max(1,document.documentElement.scrollHeight-innerHeight))),root=document.documentElement.style;root.setProperty('--progress',p.toFixed(5));root.setProperty('--sweep-y',(-5-170*p)+'vh');root.setProperty('--sweep-x',(-22+44*Math.sin(p*Math.PI*2))+'vw');root.setProperty('--ribbon-y',(52-210*p)+'vh');root.setProperty('--field-angle',(-24+50*p)+'deg');}function queueLight(){if(!frame)frame=requestAnimationFrame(light);}addEventListener('scroll',queueLight,{passive:true});addEventListener('resize',queueLight);new ResizeObserver(queueLight).observe(document.body);light();
  let mouseFrame=0,px=0,py=0;addEventListener('pointermove',e=>{if(reduced.matches||e.pointerType==='touch')return;px=(e.clientX/innerWidth-.5)*35;py=(e.clientY/innerHeight-.5)*22;if(!mouseFrame)mouseFrame=requestAnimationFrame(()=>{mouseFrame=0;document.documentElement.style.setProperty('--mx',px+'px');document.documentElement.style.setProperty('--my',py+'px');});},{passive:true});
  // Damped pointer tilt for the glass miniature. Resting drift is a separate layer.
  const toy=document.querySelector('.bloom-toy'),tilt=toy.querySelector('.toy-tilt');let tx=0,ty=0,x=0,y=0,vx=0,vy=0,toyFrame=0,last=0;
  function settle(now){const dt=Math.min((now-(last||now-16.67))/16.67,2);last=now;vx=(vx+(tx-x)*.065*dt)*Math.pow(.72,dt);vy=(vy+(ty-y)*.065*dt)*Math.pow(.72,dt);x+=vx*dt;y+=vy*dt;tilt.style.transform=`rotateX(${7-y*7}deg) rotateY(${-12+x*12}deg) rotateZ(${-2+x*1.4}deg)`;toy.style.setProperty('--shine-x',(38+x*25)+'%');toy.style.setProperty('--shine-y',(24+y*20)+'%');if(Math.abs(tx-x)+Math.abs(ty-y)+Math.abs(vx)+Math.abs(vy)>.001)toyFrame=requestAnimationFrame(settle);else{toyFrame=0;last=0;}}
  function wake(){if(!toyFrame&&!reduced.matches)toyFrame=requestAnimationFrame(settle);}
  toy.addEventListener('pointermove',e=>{if(e.pointerType==='touch'||reduced.matches)return;const r=toy.getBoundingClientRect();tx=Math.max(-1,Math.min(1,(e.clientX-r.left)/r.width*2-1));ty=Math.max(-1,Math.min(1,(e.clientY-r.top)/r.height*2-1));wake();});toy.addEventListener('pointerleave',()=>{tx=ty=0;wake();});
  reduced.addEventListener('change',()=>{if(reduced.matches){cancelAnimationFrame(toyFrame);toyFrame=0;tilt.style.transform='';tx=ty=x=y=vx=vy=0;}queueLight();});
  // The still and the ordinary link work before the muted preview is ready.
  const preview=toy.querySelector('.film-screen video');
  if(preview&&'IntersectionObserver' in window){
    let inView=false;
    const syncPreview=()=>{
      if(!inView||document.hidden||reduced.matches||navigator.connection?.saveData){
        preview.pause();
        return;
      }
      preview.muted=true;
      preview.play().catch(()=>{}); // Low Power Mode can decline autoplay.
    };
    preview.addEventListener('playing',()=>preview.classList.add('is-playing'));
    preview.addEventListener('error',()=>preview.classList.remove('is-playing'));
    new IntersectionObserver(([entry])=>{
      inView=entry.isIntersecting;
      syncPreview();
    }).observe(toy);
    reduced.addEventListener('change',syncPreview);
    document.addEventListener('visibilitychange',syncPreview);
    window.addEventListener('pageshow',syncPreview);
  }

  const features={
    assistant:{title:'有事交给萌生，先聊清楚。',description:'讨论想法，也能直接交办。确认目标和资料范围后，助手继续推进，你随时可以补充要求。',image:'assistant',label:'助手'},
    plan:{title:'开始之前，你来确认。',description:'看清目标、完成标准与资料范围，决定是否交给 Codex、是否允许联网。确认后再开始。',image:'plan',label:'计划确认'},
    tasks:{title:'需要你决定的事，一眼找到。',description:'集中查看任务与提醒，回到详情补充要求、查看结果。萌生轻量跟进，重要的问题再提醒你。',image:'tasks',label:'任务与提醒'},
    capture:{title:'想法来了，先留住它。',description:'随手记录，在灵感库回看。配置 AI 后，自动生成简短标题并辅助分类。',image:'inspiration',label:'灵感记录'},
    clipboard:{title:'刚复制过的，还在这里。',description:'回看文字和图片，按日期筛选。文字可另存为灵感或提示词。',image:'clipboard',label:'剪贴板历史'},
    prompts:{title:'好用的提示词，值得再用一次。',description:'收藏、编辑、另存，拖动排好顺序。下次需要时，直接复制常用提示词。',image:'prompts',label:'提示词库'},
    library:{title:'散落的灵感，慢慢连起来。',description:'按文章、作品、产品与 idea 分类回看，继续编辑，也可以把灵感交给助手。',image:'library',label:'灵感库'},
    search:{title:'记得一点，就能再找到。',description:'搜索灵感、剪贴板和提示词，或直接打开常用工具和设置。',image:'search',label:'统一搜索',version:'1.3.0'},
    extensions:{title:'看一眼，回到正在做的事。',description:'后台放着歌，轻点音波回到播放器。戴上蓝牙耳机、文件导出完成，或 Codex 有了结果，也能在屏幕顶部看到提示。后台播放需要 macOS 14.2 或更高版本。',image:'extensions',label:'提醒与联动',version:'1.3.0'}
  };
  const tabs=[...document.querySelectorAll('[data-feature]')],img=document.querySelector('#feature-image');
  let previewTheme='dark',selectedFeature='assistant',pictureRevision=0;
  try{const saved=localStorage.getItem('jotbloom-preview-theme');if(saved==='light')previewTheme=saved;}catch{}
  const themeButtons=[...document.querySelectorAll('[data-preview-theme]')];
  async function renderPicture(){
    const ticket=++pictureRevision,f=features[selectedFeature],theme=previewTheme;
    const src=`assets/${f.version||'1.2.1'}/${theme}-${f.image}.png`,next=new Image();next.src=src;
    themeButtons.forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.previewTheme===theme)));
    try{await next.decode();}catch{if(ticket===pictureRevision)document.querySelector('#feature-label').textContent='截图加载未完成，请重试';return;}
    if(ticket!==pictureRevision)return;
    img.src=src;img.alt=`萌生 Mac ${theme==='light'?'浅色':'深色'} · ${f.label}原生界面截图`;
    document.querySelector('.screenshot-button').dataset.theme=theme;
    document.querySelector('#feature-label').textContent=f.label;
    if(!reduced.matches)img.animate([{opacity:.3},{opacity:1}],{duration:360,easing:'cubic-bezier(.22,1,.36,1)'});
  }
  themeButtons.forEach((button,index)=>{
    button.addEventListener('click',()=>{previewTheme=button.dataset.previewTheme;try{localStorage.setItem('jotbloom-preview-theme',previewTheme);}catch{}renderPicture();});
    button.addEventListener('keydown',e=>{if(e.key==='ArrowLeft'||e.key==='ArrowRight'){e.preventDefault();const next=themeButtons[1-index];next.focus();next.click();}});
  });
  function select(tab){const f=features[tab.dataset.feature];tabs.forEach(t=>{t.setAttribute('aria-selected',String(t===tab));t.tabIndex=t===tab?0:-1;});document.querySelector('#feature-panel').setAttribute('aria-labelledby',tab.id);document.querySelector('#feature-heading').textContent=f.title;document.querySelector('#feature-description').textContent=f.description;document.querySelector('#feature-label').textContent=f.label;selectedFeature=tab.dataset.feature;renderPicture();optical(document.querySelector('#feature-heading'));}
  tabs.forEach((tab,i)=>{tab.addEventListener('click',()=>select(tab));tab.addEventListener('keydown',e=>{let next;if(e.key==='ArrowRight')next=(i+1)%tabs.length;if(e.key==='ArrowLeft')next=(i+tabs.length-1)%tabs.length;if(e.key==='Home')next=0;if(e.key==='End')next=tabs.length-1;if(next!==undefined){e.preventDefault();select(tabs[next]);tabs[next].focus();}});});
  const imageDialog=document.querySelector('.image-dialog'),message=document.querySelector('.message-dialog');
  function zoom(){imageDialog.querySelector('img').src=img.src;imageDialog.querySelector('img').alt=img.alt;imageDialog.showModal();}document.querySelector('#zoom').addEventListener('click',zoom);document.querySelector('.screenshot-button').addEventListener('click',zoom);
  document.querySelector('.shelf-preview').addEventListener('click',()=>{const source=document.querySelector('.shelf-preview img');imageDialog.querySelector('img').src=source.src;imageDialog.querySelector('img').alt=source.alt;imageDialog.showModal();});
  // Let the real attachment link start downloading first. No star gate and no
  // claim that the browser has completed a download (not observable cross-origin).
  document.querySelectorAll('[data-download]').forEach(link=>link.addEventListener('click',event=>{if(event.ctrlKey||event.metaKey||event.shiftKey||event.altKey)return;setTimeout(()=>{if(!message.open)message.showModal();},350);}));
  document.querySelectorAll('dialog').forEach(dialog=>{dialog.querySelectorAll('.close,.close-message').forEach(b=>b.addEventListener('click',()=>dialog.close()));dialog.addEventListener('click',e=>{if(e.target===dialog){const r=dialog.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)dialog.close();}});});
  // Reserve the largest single answer so document height and the scroll-driven
  // light field stay constant while answers cross-expand. Keep native details
  // semantics and keyboard activation; only intercept the visual transition.
  const questionBox=document.querySelector('.questions'),questions=[...questionBox.querySelectorAll('details')],answerAnimations=new Map();
  let activeQuestion=questions.find(q=>q.open)||null;
  questions.forEach(q=>{q.removeAttribute('name');q.dataset.expanded=String(q===activeQuestion);q.querySelector('summary').setAttribute('aria-expanded',String(q===activeQuestion));});
  function reserveAnswers(){
    const clone=questionBox.cloneNode(true);clone.style.cssText=`position:fixed;left:-10000px;top:0;width:${questionBox.getBoundingClientRect().width}px;visibility:hidden;pointer-events:none;min-height:0;`;
    clone.setAttribute('aria-hidden','true');clone.inert=true;document.body.append(clone);
    let collapsed=0,largest=0;
    clone.querySelectorAll('details').forEach(q=>{q.open=true;const answer=q.querySelector(':scope > div');answer.style.height='auto';answer.style.overflow='visible';const height=answer.getBoundingClientRect().height;collapsed+=q.getBoundingClientRect().height-height;largest=Math.max(largest,height);});
    clone.remove();questionBox.style.minHeight=Math.ceil(collapsed+largest+1)+'px';
  }
  function switchQuestion(next,animate=true){
    const heights=new Map(questions.map(q=>[q,q.open?q.querySelector(':scope > div').getBoundingClientRect().height:0]));
    activeQuestion=next;
    questions.forEach(q=>{
      const answer=q.querySelector(':scope > div'),opening=q===next,from=heights.get(q);
      answerAnimations.get(q)?.cancel();answerAnimations.delete(q);
      q.dataset.expanded=String(opening);q.querySelector('summary').setAttribute('aria-expanded',String(opening));
      if(!animate||reduced.matches){q.open=opening;answer.style.height='';answer.style.overflow='';return;}
      if(!q.open&&!opening)return;
      q.open=true;answer.style.height='auto';const to=opening?answer.getBoundingClientRect().height:0;
      answer.style.height=from+'px';answer.style.overflow='hidden';
      const animation=answer.animate([{height:from+'px'},{height:to+'px'}],{duration:320,easing:'cubic-bezier(.22,1,.36,1)',fill:'forwards'});answerAnimations.set(q,animation);
      animation.onfinish=()=>{if(answerAnimations.get(q)!==animation)return;q.open=opening;answer.style.height='';answer.style.overflow='';animation.cancel();answerAnimations.delete(q);};
    });
  }
  questions.forEach(q=>q.querySelector('summary').addEventListener('click',e=>{e.preventDefault();switchQuestion(activeQuestion===q?null:q);}));
  reserveAnswers();document.fonts.ready.then(reserveAnswers);
  let questionWidth=questionBox.clientWidth,questionFrame=0;
  // Measuring answers changes the observed box. Resize on the next frame,
  // outside WebKit's current resize notification cycle.
  new ResizeObserver(()=>{
    if(questionFrame||questionWidth===questionBox.clientWidth)return;
    questionFrame=requestAnimationFrame(()=>{
      questionFrame=0;
      const width=questionBox.clientWidth;
      if(width===questionWidth)return;
      questionWidth=width;
      switchQuestion(activeQuestion,false);
      reserveAnswers();
    });
  }).observe(questionBox);
  reduced.addEventListener('change',()=>{switchQuestion(activeQuestion,false);reserveAnswers();});

  // Center each explicit line by its text glyphs, assigning punctuation no weight.
  const opticalTargets=[...document.querySelectorAll('.section-title h2,.shortcut h2,#feature-heading')];
  function optical(el){if(!el.querySelector('.optical-line')){const lines=el.innerHTML.split(/<br\s*\/?\s*>/i).map(s=>{const tmp=document.createElement('span');tmp.innerHTML=s;return tmp.textContent;});el.replaceChildren();lines.forEach(text=>{const line=document.createElement('span');line.className='optical-line';const run=document.createElement('span');run.className='optical-run';run.textContent=text;line.append(run);el.append(line);});}
    el.querySelectorAll('.optical-run').forEach(run=>{run.style.transform='none';const node=run.firstChild;if(!node)return;const rect=run.getBoundingClientRect(),range=document.createRange();let weighted=0,mass=0;for(let i=0;i<node.length;i++){if(/[\p{P}\s]/u.test(node.textContent[i]))continue;range.setStart(node,i);range.setEnd(node,i+1);const r=range.getBoundingClientRect();weighted+=(r.left+r.width/2)*r.width;mass+=r.width;}const correction=mass?rect.left+rect.width/2-weighted/mass:0;run.style.transform=`translateX(${correction}px)`;});
  }
  function layout(){opticalTargets.forEach(optical);const desc=document.querySelector('#feature-description'),heading=document.querySelector('#feature-heading'),copy=document.createElement('div');copy.className='caption-measure';copy.style.width=document.querySelector('.feature-caption').clientWidth+'px';document.body.append(copy);let max=0;Object.values(features).forEach(f=>{copy.replaceChildren();const h=document.createElement('h3'),p=document.createElement('p');h.textContent=f.title;p.textContent=f.description;copy.append(h,p);max=Math.max(max,copy.getBoundingClientRect().height);});copy.remove();document.querySelector('.feature-caption').style.minHeight=Math.ceil(max+8)+'px';}
  select(tabs[0]);layout();document.fonts.ready.then(layout);let sizing=0;addEventListener('resize',()=>{cancelAnimationFrame(sizing);sizing=requestAnimationFrame(layout);});
})();

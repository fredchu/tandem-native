import {Book} from './upstream/src/reader/engine'
import {buildIndex,rangeOf} from './upstream/src/reader/textindex'
import {stage,type Slot} from './stage'
import {lead,startAt} from './lead'

// 一張不接受操作的預覽卡。原卡直到翻完才捲動，取消時進度、選字與跟讀都留在原位。
export function pager(host:HTMLElement,current:()=>Book,jump:(n:number,pos:any)=>Promise<boolean>,
  loading:()=>boolean,changed:()=>void,flow:(vertical:boolean)=>string,
  settled:(root:HTMLElement)=>Promise<unknown>,speaking:()=>number){
  // 系統的減少動態，或使用者選了直接換
  const reduced=()=>({matches:document.body.dataset.anim==='off'||matchMedia('(prefers-reduced-motion: reduce)').matches})
  const preview=document.createElement('div')
  preview.className='card under'
  preview.setAttribute('aria-hidden','true')
  // 下一章還沒備好時，先滑進來的章名頁
  const title=document.createElement('div')
  title.className='card under'
  title.setAttribute('aria-hidden','true')
  const sheet=document.createElement('div')
  sheet.className='sheet'
  sheet.setAttribute('aria-hidden','true')
  const chapters=stage(host,host.querySelector('article')!,current,settled,arrived)
  let moving=preview,toEnd=false  // 正在滑進來的卡；跨章時要停在章尾還是章首
  let follow:((el:HTMLElement)=>void)|undefined
  let copy:Book|undefined, finish:(()=>void)|undefined
  const cache=new Map<number,{from:number,to:number,clip:string}>()
  let warm=0,crossing=false
  const queue:number[]=[]
  async function cross(dest:number,end:boolean){
    crossing=true
    try{await jump(dest,end?{frac:1}:null)}
    finally{
      crossing=false
      uncover()
      if(current().ch!==dest||loading())queue.length=0
      else drain()
    }
  }
  function drain(){
    if(queue.length&&!finish&&!crossing)turn(queue.shift()!)
  }
  let direction=0,width=0,chapter=-1,offset=0
  let start:{x:number,y:number,time:number,last:number,when:number,v:number,dragged:boolean}|undefined
  const translate=(x:number)=>'translate3d('+x+'px,0,0)'
  // 複製文字時瀏覽器不會複製 CSS Highlight，僅在預覽顯示期間加上對應範圍。
  const mirrored:(()=>void)[]=[]
  function mirror(root:HTMLElement,clone:HTMLElement){
    function match(node:Node):Node{
      if(node===root)return clone
      const parent=node.parentNode!
      return match(parent).childNodes[Array.prototype.indexOf.call(parent.childNodes,node)]
    }
    for(const name of ['mark','note','now']){
      const group=CSS.highlights?.get(name)
      if(!group)continue
      for(const r of [...group]){
        if(!root.contains(r.startContainer)||!root.contains(r.endContainer))continue
        const other=document.createRange()
        other.setStart(match(r.startContainer),r.startOffset)
        other.setEnd(match(r.endContainer),r.endOffset)
        group.add(other)
        mirrored.push(()=>group.delete(other))
      }
    }
  }
  // 下一章的畫線與正在唸的那句也要先畫好，不然停下才冒出來
  function light({n,book}:Slot){
    const add=(name:string,r:Range|null)=>{
      if(!r||!CSS.highlights)return
      const group=CSS.highlights.get(name)??new Highlight()
      group.add(r)
      CSS.highlights.set(name,group)
      mirrored.push(()=>group.delete(r))
    }
    for(const m of current().marks){
      if(m.ch!==n||!book.ix)continue
      const r=rangeOf(book.ix,m.start,Math.min(m.end,book.ix.T.length))
      add('mark',r)
      if(m.note)add('note',r)
    }
    add('now',book.cueRange(speaking()))
  }
  function hide(){
    for(const remove of mirrored.splice(0))remove()
    moving.style.transform=host.style.transform=''
    moving.classList.remove('next')
    direction=0
  }
  function uncover(){
    title.classList.remove('over')
    if(!direction)title.remove()
  }
  // 停在跟正式換章同一處、同樣裁切。要在原位量，滑到畫面外就找不到行
  function put(slot:Slot,end:boolean){
    const {book,root}=slot
    const at=[end,host.clientWidth,host.clientHeight,root.offsetHeight].join()  // 圖晚到也會變高
    if([root,root.querySelector('p')||root].some(el=>getComputedStyle(el).writingMode.includes('vertical'))&&flow(true)!=='page')return false
    if(slot.at===at)return true
    book.flow='page'
    if(end)book.frac=1
    else book.resetScroll()
    slot.at=at
    return true
  }
  function arrived(slot:Slot){
    if(current().flow!=='page')return
    if(direction&&moving===title&&slot.n===chapter&&put(slot,toEnd)){
      slot.card.classList.add('next')
      slot.card.style.transform=title.style.transform
      follow?.(slot.card)
      moving=slot.card
      title.style.transform=''
      title.classList.remove('next')
      title.remove()
      light(slot)
    }else if(!loading()&&Math.abs(slot.n-current().ch)===1)put(slot,slot.n<current().ch)
  }
  function rest(){
    start=undefined
    finish?.()
    clearTimeout(warm)
    if(direction){hide();title.remove()}
  }
  function forget(){
    cache.clear()
    preview.remove()
    sheet.remove()
    preview.replaceChildren()
    copy=undefined
    pairs=[]
  }
  function clear(){
    rest()
    forget()
    chapters.clear()
  }
  function prepare(){
    const b=current()
    if(!b||b.flow!=='page'||loading()||direction||reduced().matches||copy)return
    const root=document.createElement('div')
    root.className=b.root.className
    root.dataset.part=b.root.dataset.part
    root.append(...Array.from(b.root.childNodes,n=>n.cloneNode(true)))
    preview.replaceChildren(root)
    hide()
    host.after(preview,sheet)
    copy=new Book(b.item,preview,root,document.createElement('div'))
    copy.flow='page'
    const twins=root.querySelectorAll('img')
    pairs=Array.from(b.root.querySelectorAll('img'),(img,i)=>({img,twin:twins[i],look:''}))
    schedule()
  }
  // 複製品的圖會自己重載，跟正式卡不同時到，高度一差斷頁就錯。大小一律照正式卡上那張現在的樣子
  let pairs:{img:HTMLImageElement,twin:HTMLImageElement,look:string}[]=[]
  const lookOf=(img:HTMLImageElement)=>{const {width,height}=img.getBoundingClientRect();return {width,height,look:[width,height,img.className].join()}}
  const late=()=>pairs.some(({img,look})=>look!==lookOf(img).look)
  // 滑動途中圖到了，先算好的落點已經不對。預覽卡還是使用者看到的樣子：找出它最上面那一行字或圖，正式卡就從那裡開始
  function land(clip:string){
    startAt(current(),lead(copy!.root,buildIndex(copy!.root),clip))
    match()
  }
  function match(){
    let changed=false
    const looks=pairs.map(({img})=>lookOf(img))
    pairs.forEach((pair,i)=>{
      const {img,twin}=pair,{width,height,look}=looks[i]
      if(pair.look===look)return
      pair.look=look
      changed=true
      if(twin.classList.contains('broken')&&!img.classList.contains('broken')){twin.removeAttribute('src');twin.src=img.src}  // 後來補到的圖。先拿掉，WebKit 才肯重載
      twin.className=img.className
      // display 也要定住：抓不到的圖會從行內變成自己一行，複製品自己先失敗時上面每張都矮幾點，整頁就滑掉
      Object.assign(twin.style,{display:getComputedStyle(img).display,boxSizing:'border-box',width:width+'px',height:height+'px',minHeight:'0',maxWidth:'none',maxHeight:'none'})
    })
    if(changed)cache.clear()
  }
  // 預先量好前後頁，拖動時只移卡片。留在原卡後面才能用 elementsFromPoint 找跨頁的行。
  function measure(d:number){
    const from=host.scrollTop
    match()
    if(cache.get(d)?.from===from)return
    preview.scrollTop=from
    copy!.page(d,false)
    cache.set(d,{from,to:preview.scrollTop,clip:copy!.root.style.clipPath})
  }
  function schedule(invalidate=true){
    clearTimeout(warm)
    if(invalidate){cache.clear();chapters.stale()}
    warm=window.setTimeout(()=>{
      if(!copy||direction||loading())return
      const b=current()
      if(!b.atEnd())measure(1)
      warm=window.setTimeout(()=>{
        if(!copy||direction||loading())return
        if(!b.atStart())measure(-1)
        warm=window.setTimeout(near,45)
      },45)
    },45)
  }
  // 離章首、章尾兩頁內就先備好隔壁那章
  const missed=new Set<number>()
  function near(){
    if(!copy||direction||loading())return
    chapters.trim()
    const b=current(),left=host.scrollHeight-host.clientHeight-host.scrollTop
    for(const [n,far] of [[b.ch+1,left],[b.ch-1,host.scrollTop]]){
      if(n<0||n>=b.chapterCount||far>host.clientHeight*2||missed.has(n))continue
      const slot=chapters.load(n)
      if(slot.ready)put(slot,n<b.ch)
      else slot.done.catch(()=>missed.add(n))  // 抓不到就等真的翻過去再試，不一直重抓
    }
  }
  function adjacent(d:number){
    const b=current()
    return d>0&&b.atEnd()?b.ch+1:d<0&&b.atStart()?b.ch-1:b.ch
  }
  function move(x:number){
    offset=Math.sign(x)*Math.min(width,Math.abs(x))
    host.style.transform=translate(offset)
    moving.style.transform=translate(offset+direction*width)
  }
  function begin(d:number,dest=adjacent(d),end=d<0){
    if(direction===d)return true
    if(direction){hide();title.remove()}
    const b=current()
    chapter=dest
    if(chapter<0||chapter>=b.chapterCount)return false
    width=host.clientWidth
    if(chapter===b.ch){
      prepare()
      if(!copy)return false
      moving=preview
      measure(d)
      const page=cache.get(d)!
      if(preview.scrollTop!==page.to)preview.scrollTop=page.to
      if(copy.root.style.clipPath!==page.clip)copy.root.style.clipPath=page.clip
      mirror(b.root,copy.root)
    }else{
      toEnd=end
      const slot=chapters.load(chapter)
      if(slot.ready&&put(slot,end)){
        moving=slot.card
        light(slot)
      }else{
        const name=document.createElement('article')
        name.className='bk'
        name.textContent=b.item.chapters[chapter].title
        title.replaceChildren(name)
        host.after(title)
        moving=title
      }
    }
    direction=d
    if(!sheet.isConnected)host.after(sheet)
    moving.classList.add('next')
    move(0)
    return true
  }
  function settle(commit:boolean,button=false){
    const d=direction,b=current(),dest=chapter,tail=toEnd
    const end=commit?-d*width:0
    const opts={duration:Math.max(100,210*Math.abs(end-offset)/width),easing:'cubic-bezier(.22,.61,.36,1)',fill:'both' as const}
    const slide=(el:HTMLElement,x:number)=>el.animate([{transform:translate(offset+x)},{transform:translate(end+x)}],opts)
    const a=slide(host,0)
    let c=slide(moving,d*width)
    follow=el=>{
      const next=slide(el,d*width)
      next.currentTime=c.currentTime
      c.cancel()
      c=next
      // 兩張卡要共用同一個起跑時間，不然中間會開一條縫
      a.ready.then(()=>{if(c===next&&finish)next.startTime=a.startTime}).catch(()=>{})
    }
    const done=()=>{
      if(finish!==done)return
      finish=follow=undefined
      a.cancel();c.cancel()
      hide()
      if(moving===title){
        // 還沒備好：章名頁先蓋著，換好才拿開
        if(commit)title.classList.add('over')
        else title.remove()
      }
      if(commit){
        if(!button)host.dispatchEvent(new Event('pageTurn'))
        if(dest!==b.ch)void cross(dest,tail).finally(()=>landed?.())
        else {
          // 預覽已按同一版面算好斷行。收尾不再重做一次 elementsFromPoint。
          const page=cache.get(d)
          if(page&&late())land(page.clip)
          else if(page){
            host.scrollTop=page.to
            b.root.style.clipPath=page.clip
            if(b.item.audio)b.clip() // 跟讀另需要引擎內部的可見上下界
          }else b.page(d,false)
        }
      }
      schedule(false)
      changed()
      drain()
    }
    finish=done
    a.onfinish=done
  }
  function turn(d:number){
    finish?.()
    if(crossing){queue.push(d);return}
    if(loading())return
    const b=current()
    if(b.flow==='page'&&!reduced().matches){
      if(begin(d))settle(true)
      return
    }
    b.stopAnim()
    const dest=adjacent(d)
    if(dest<0||dest>=b.chapterCount)return
    host.dispatchEvent(new Event('pageTurn'))
    if(dest!==b.ch)void cross(dest,d<0)
    else {b.page(d,!reduced().matches);drain()}
  }
  // 按上一章、下一章：跟翻頁一樣滑過去，停在章首。滑不了就回 false，由原本的換章接手
  let landed:(()=>void)|undefined
  async function go(n:number){
    const b=current(),from=b?.ch,d=n-from
    const able=()=>current()===b&&b.ch===from&&b.flow==='page'&&!loading()&&!crossing&&!direction&&document.visibilityState==='visible'
    finish?.()
    if(Math.abs(d)!==1||n<0||n>=b.chapterCount||reduced().matches||!able())return false
    let failed=false
    await Promise.race([chapters.load(n).shown.catch(()=>{failed=true}),new Promise(done=>setTimeout(done,250))])
    if(failed||!able()||!begin(d,n,false))return false
    const arrive=new Promise<void>(done=>landed=done)
    settle(true,true)
    await arrive
    return true
  }
  host.addEventListener('touchstart',e=>{
    finish?.()
    const t=e.touches[0],time=performance.now()
    start=['page','cols'].includes(current()?.flow)&&(!loading()||crossing)&&e.touches.length===1&&t.clientX>24&&getSelection()?.isCollapsed
      ?{x:t.clientX,y:t.clientY,time,last:t.clientX,when:time,v:0,dragged:false}:undefined
    if(!start&&direction)settle(false)
  },{passive:true})
  function cancel(){
    start=undefined
    if(direction&&!finish)settle(false)
  }
  host.addEventListener('touchcancel',cancel)
  function drag(t:Touch,release:boolean){
    const s=start
    if(!s)return
    const x=t.clientX,dx=x-s.x,dy=t.clientY-s.y,now=performance.now()
    if(!getSelection()?.isCollapsed||(!direction&&s.last===s.x&&now-s.time>500))return cancel()
    if(!direction&&(Math.abs(dx)<8||Math.abs(dx)<Math.abs(dy)*1.5))return
    s.dragged=true
    if(x!==s.last){
      s.v=(x-s.last)/Math.max(8,now-s.when)
      s.last=x;s.when=now
    }
    const d=dx===0&&direction?direction:dx<0?1:-1
    const slides=current().flow==='page'&&!reduced().matches  // 雙欄不跟著手指，放手才翻
    if(!crossing&&slides&&begin(d))move(dx)
    if(!release)return
    const fast=now-s.when<100&&-d*s.v>.5&&Math.abs(dx)>=16
    const commit=Math.abs(dx)>=(direction?width:host.clientWidth)*.25||fast
    if(direction)settle(commit)
    else if((crossing||!slides)&&(slides?commit:Math.abs(dx)>=45||fast))turn(d)
  }
  host.addEventListener('touchmove',e=>drag(e.touches[0],false),{passive:true})
  host.addEventListener('touchend',e=>{
    drag(e.changedTouches[0],true)
    // WebKit 可能在放手後補送 click。只取消這根手指的預設點擊，不擋下一次點按。
    if(start?.dragged)e.preventDefault()
    start=undefined
  },{passive:false})
  return {turn,go,clear,rest,prepare,schedule,
    load:(n:number)=>chapters.load(n),
    adopt(slot:Slot){
      forget()
      missed.clear()
      chapters.adopt(slot)
      chapters.trim()
      uncover()
    },
    crossing:()=>crossing,busy:()=>!!direction}
}

import {Book} from './upstream/src/reader/engine'

// 一張不接受操作的預覽卡。原卡直到翻完才捲動，取消時進度、選字與跟讀都留在原位。
export function pager(host:HTMLElement,current:()=>Book,jump:(n:number,pos:any)=>Promise<void>,
  loading:()=>boolean,changed:()=>void){
  const reduced=()=>matchMedia('(prefers-reduced-motion: reduce)')
  const preview=document.createElement('div')
  preview.className='card'
  preview.setAttribute('aria-hidden','true')
  let copy:Book|undefined, finish:(()=>void)|undefined
  const cache=new Map<number,{from:number,to:number,clip:string}>()
  let warm=0,crossing=false
  const queue:number[]=[]
  async function cross(dest:number,d:number){
    crossing=true
    try{await jump(dest,d>0?null:{frac:1})}
    finally{
      crossing=false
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
  function hide(){
    for(const remove of mirrored.splice(0))remove()
    preview.style.transform=host.style.transform=''
    direction=0
  }
  function clear(){
    start=undefined
    finish?.()
    clearTimeout(warm)
    cache.clear()
    hide()
    preview.remove()
    preview.replaceChildren()
    copy=undefined
  }
  function prepare(){
    const b=current()
    if(!b||b.flow!=='page'||loading()||direction||reduced().matches||copy)return
    const root=document.createElement('div')
    root.className=b.root.className
    root.append(...Array.from(b.root.childNodes,n=>n.cloneNode(true)))
    preview.replaceChildren(root)
    hide()
    host.after(preview)
    preview.style.zIndex='-1'
    copy=new Book(b.item,preview,root,document.createElement('div'))
    copy.flow='page'
    schedule()
  }
  // 預先量好前後頁，拖動時只移卡片。留在原卡後面才能用 elementsFromPoint 找跨頁的行。
  function measure(d:number){
    const from=host.scrollTop
    if(cache.get(d)?.from===from)return
    preview.scrollTop=from
    copy!.page(d,false)
    cache.set(d,{from,to:preview.scrollTop,clip:copy!.root.style.clipPath})
  }
  function schedule(invalidate=true){
    clearTimeout(warm)
    if(invalidate)cache.clear()
    warm=window.setTimeout(()=>{
      if(!copy||direction||loading())return
      const b=current()
      if(!b.atEnd())measure(1)
      warm=window.setTimeout(()=>{
        if(copy&&!direction&&!loading()&&!b.atStart())measure(-1)
      },45)
    },45)
  }
  function adjacent(d:number){
    const b=current()
    return d>0&&b.atEnd()?b.ch+1:d<0&&b.atStart()?b.ch-1:b.ch
  }
  function move(x:number){
    offset=Math.sign(x)*Math.min(width,Math.abs(x))
    host.style.transform=translate(offset)
    preview.style.transform=translate(offset+direction*width)
  }
  function begin(d:number){
    if(direction===d)return true
    if(direction){
      if(chapter!==current().ch){copy=undefined;preview.remove()}
      hide()
    }
    const b=current()
    chapter=adjacent(d)
    if(chapter<0||chapter>=b.chapterCount)return false
    prepare()
    if(!copy)return false
    width=host.clientWidth
    direction=d
    if(chapter===b.ch){
      if(cache.get(d)?.from!==host.scrollTop)measure(d)
      const page=cache.get(d)!
      if(preview.scrollTop!==page.to)preview.scrollTop=page.to
      if(copy.root.style.clipPath!==page.clip)copy.root.style.clipPath=page.clip
      mirror(b.root,copy.root)
    }else{
      const next=copy
      next.s2t=b.s2t
      next.root.textContent=b.item.chapters[chapter].title
      // 預覽不把下一章的樣式插進目前文件。正式換章仍走原來的載入與錯誤處理。
      void next.show(chapter).then(()=>{
        if(copy!==next||!direction)return
        const x=offset
        preview.style.transform=''
        next.frac=d>0?0:1
        move(x)
      }).catch(()=>{})
    }
    move(0)
    return true
  }
  function settle(commit:boolean){
    const d=direction,b=current(),dest=chapter
    const end=commit?-d*width:0
    const opts={duration:Math.max(100,210*Math.abs(end-offset)/width),easing:'cubic-bezier(.22,.61,.36,1)',fill:'both' as const}
    const slide=(el:HTMLElement,x:number)=>el.animate([{transform:translate(offset+x)},{transform:translate(end+x)}],opts)
    const a=slide(host,0),c=slide(preview,d*width)
    const done=()=>{
      if(finish!==done)return
      finish=undefined
      a.cancel();c.cancel()
      hide()
      if(dest!==b.ch){copy=undefined;preview.remove()}
      if(commit){
        host.dispatchEvent(new Event('pageTurn'))
        if(dest!==b.ch)void cross(dest,d)
        else {
          // 預覽已按同一版面算好斷行。收尾不再重做一次 elementsFromPoint。
          const page=cache.get(d)
          if(page){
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
    if(dest!==b.ch)void cross(dest,d)
    else {b.page(d,!reduced().matches);drain()}
  }
  host.addEventListener('touchstart',e=>{
    finish?.()
    const t=e.touches[0],time=performance.now()
    start=current()?.flow==='page'&&(!loading()||crossing)&&e.touches.length===1&&t.clientX>24&&getSelection()?.isCollapsed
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
    if(!crossing&&!reduced().matches&&begin(d))move(dx)
    if(!release)return
    const fast=now-s.when<100&&-d*s.v>.5&&Math.abs(dx)>=16
    const commit=Math.abs(dx)>=(direction?width:host.clientWidth)*.25||fast
    if(direction)settle(commit)
    else if((crossing||reduced().matches)&&commit)turn(d)
  }
  host.addEventListener('touchmove',e=>drag(e.touches[0],false),{passive:true})
  host.addEventListener('touchend',e=>{
    drag(e.changedTouches[0],true)
    // WebKit 可能在放手後補送 click。只取消這根手指的預設點擊，不擋下一次點按。
    if(start?.dragged)e.preventDefault()
    start=undefined
  },{passive:false})
  return {turn,clear,prepare,schedule,crossing:()=>crossing,busy:()=>!!direction}
}

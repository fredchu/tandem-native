import type {Book} from './upstream/src/reader/engine'
// 跟讀：標出正在唸的那句，自己捲過去。使用者把它捲出畫面就不再跟，直到他要求回來或那句又出現在畫面上
export function listening(host:HTMLElement,tools:{
  book:()=>Book,loading:()=>boolean,openAt:(n:number,pos:any)=>Promise<boolean>,
  hush:()=>void,pin:()=>void,arrived:()=>void,post:(data:object)=>void
}){
  const tab=document.createElement('i')
  tab.id='now'
  tab.hidden=true
  host.append(tab)
  let cue=-1,playing=false,away=false,touching=false,scrolledAt=0,gliding=0,landedAt=0,later=0
  let leading=0,asked=false  // 正在為了跟讀換章；換章時使用者按了「回到正在唸的地方」
  const calm=matchMedia('(prefers-reduced-motion: reduce)')
  const busy=()=>touching||Date.now()-scrolledAt<1500  // 手還在捲，這時不要搶
  function setAway(next:boolean){
    if(next!==away)tools.post({away:next})
    away=next
  }
  // 底色由引擎畫，左側橘紅標記自己畫。回傳那句在內文的範圍，不在這一章就沒有
  function paint(){
    const book=tools.book()
    const range=cue>=0?book.highlight(cue):book.highlight(null)
    const rects=range&&book.flow==='y'?range.getClientRects():null
    tab.hidden=!rects?.length
    if(rects?.length){
      const top=rects[0].top,box=host.getBoundingClientRect()
      tab.style.top=top-box.top+host.scrollTop+'px'
      tab.style.left=book.root.getBoundingClientRect().left-box.left-14+'px'
      tab.style.height=Math.max(20,rects[rects.length-1].bottom-top)+'px'
    }
    return range
  }
  function land(){
    clearTimeout(gliding)
    gliding=0
    landedAt=Date.now()
    tools.hush()
  }
  function goTo(range:Range,still=false){
    const book=tools.book(),at=range.getBoundingClientRect(),box=host.getBoundingClientRect()
    const near=book.flow==='y'&&Math.abs(at.top-box.top)<box.height*2
    clearTimeout(gliding)
    if(!still&&near&&!calm.matches&&document.visibilityState==='visible')return glide(range,at,box)
    gliding=0
    book.scrollToRange(range,'center',false)
    tools.pin()
    book.clip()
    land()
  }
  // 自己一格一格捲，每格都給絕對位置。系統的平滑捲動會跟之後設的位置互相蓋掉
  function glide(range:Range,at:DOMRect,box:DOMRect){
    const from=host.scrollTop,began=performance.now()
    const to=Math.max(0,Math.min(host.scrollHeight-host.clientHeight,
      from+at.top-box.top-(box.height-Math.min(at.height,box.height*.6))*.38))
    // 畫面沒在更新就不會有下一格，時間到直接到位
    const mine=gliding=window.setTimeout(()=>{if(gliding===mine)goTo(range,true)},900)
    const step=(now:number)=>{
      if(gliding!==mine)return
      const t=Math.min(1,Math.max(0,now-began)/350)
      host.scrollTop=from+(to-from)*(1-(1-t)**3)
      t<1?requestAnimationFrame(step):land()
    }
    requestAnimationFrame(step)
  }
  // 聲音到了第 next 句。force：使用者剛跳到那裡，一定要帶他過去
  async function listen(next:number,nowPlaying:boolean,force=false){
    const began=nowPlaying&&!playing
    clearTimeout(later)
    playing=nowPlaying
    cue=next
    if(tools.loading()){asked=cue>=0&&(asked||force);return}  // 開好那一章時會再叫 opened
    const book=tools.book(),lead=force||began||playing&&!away&&!busy()
    if(cue>=0&&!book.hasCue(cue)&&lead){
      const n=book.chapterOfCue(cue)
      if(n!==book.ch){
        leading++
        const there=await tools.openAt(n,{cue}).finally(()=>leading--)
        if(!there)return tools.loading()?setAway(playing):opened()
        tools.arrived()
        // 開的時候聲音又往前唸了，或使用者要求回來：照最新的再走一次
        if(cue!==next||asked)return again()
      }
    }
    const range=paint()
    if(cue<0||!playing&&!force)return setAway(false)
    if(range&&book.inView(range))return setAway(false)
    if(range&&lead)goTo(range)
    // 手才剛撥過、原本還在跟：等手停了再帶過去
    else if(!away&&busy()){later=window.setTimeout(()=>void listen(cue,playing),1600);return}
    setAway(!range||!lead)
  }
  function again(){
    const force=asked
    asked=false
    return listen(cue,playing,force)
  }
  // 一章開好了。自己為了跟讀開的，由 listen 接著做
  function opened(){
    if(leading)return
    if(asked)void again()
    else check()
  }
  // 版面或章換了、使用者捲過：重畫，看那句還在不在畫面上
  function check(){
    if(cue<0)return
    const range=paint()
    setAway(playing&&(!range||!tools.book().inView(range)))
  }
  // 版面重排後還在跟：直接回到那句。沒在跟就回 false，由讀到的地方決定
  const following=()=>playing&&!away&&cue>=0&&tools.book().hasCue(cue)
  function keep(){
    const range=paint()
    if(!range)return false
    goTo(range,true)
    setAway(false)
    return true
  }
  for(const name of ['touchstart','wheel'])host.addEventListener(name,()=>{
    touching=name==='touchstart'
    landedAt=0
    if(gliding){clearTimeout(gliding);gliding=0}
  },{passive:true})
  for(const name of ['touchend','touchcancel'])host.addEventListener(name,()=>{touching=false},{passive:true})
  return {
    api:{listen,back:()=>listen(cue,playing,true)},
    check,opened,following,keep,
    cue:()=>cue,
    stop(){clearTimeout(gliding);gliding=0},
    gliding:()=>gliding>0||Date.now()-landedAt<400,  // 捲完的尾巴也算自己捲的
    scrolled(){scrolledAt=Date.now();check()},
    // 點在有聲音的字上才算，點空白處照舊叫出上下列
    tap(event:MouseEvent){
      const book=tools.book()
      if(!book.item.audio||!book.root.contains(event.target as Node)||event.target===book.root)return false
      const i=book.cueAtPoint(event.clientX,event.clientY),range=i<0?null:book.cueRange(i)
      const on=range&&[...range.getClientRects()].some(r=>event.clientY>=r.top-6&&event.clientY<=r.bottom+6)
      if(!on)return false
      tools.post({passage:book.cues[i].start})
      return true
    }
  }
}

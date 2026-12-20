import {getS2T,type Book} from './upstream/src/reader/engine'

export function typography(host:HTMLElement,current:()=>Book, jump:(n:number,pos:any)=>Promise<boolean>,
  openAt:(n:number,pos:any)=>Promise<boolean>, loading:()=>boolean){
  const data=document.body.dataset
  let pages=false, sequence=0
  function apply(options:any={}){
    data.font=options.font??'sans'
    data.align=options.align??'book'
    data.vertical=options.vertical??'book'
    data.bi=options.bilingual??'both'
    pages=options.layout==='pages'
    return JSON.stringify(options)
  }
  function flow(vertical:boolean){
    if(data.vertical==='on'||(data.vertical!=='off'&&vertical))return 'vrl'
    return pages&&!current().item.imageBook?'page':'y'
  }
  async function convert(on:boolean){
    const book=current(), mine=++sequence
    const converter=on?await getS2T():null
    // 正在換章就等它開好，不然會把人拉回原來那章
    while(loading()&&host.isConnected&&mine===sequence)await new Promise(done=>setTimeout(done,30))
    if(current()!==book||mine!==sequence)return
    const {off}=book.topPos()
    book.s2t=converter
    await openAt(book.ch,{ch:book.ch,off})
  }
  function turn(d:number){
    const book=current()
    book.stopAnim()
    if(d>0&&book.atEnd()&&book.ch+1<book.chapterCount)return void jump(book.ch+1,null)
    if(d<0&&book.atStart()&&book.ch>0)return void jump(book.ch-1,{frac:1})
    book.page(d,!matchMedia('(prefers-reduced-motion: reduce)').matches)
  }
  let start:{x:number,y:number,at:number}|undefined
  host.addEventListener('touchstart',e=>{
    const t=e.touches[0]
    start=current()?.flow==='page'&&e.touches.length===1&&t.clientX>24&&getSelection()?.isCollapsed
      ?{x:t.clientX,y:t.clientY,at:Date.now()}:undefined
  },{passive:true})
  host.addEventListener('touchcancel',()=>{start=undefined})
  host.addEventListener('touchend',e=>{
    const origin=start
    start=undefined
    if(!origin||Date.now()-origin.at>=800||getSelection()?.isCollapsed===false)return
    const t=e.changedTouches[0],dx=t.clientX-origin.x,dy=t.clientY-origin.y
    if(Math.abs(dx)>=45&&Math.abs(dx)>=Math.abs(dy)*1.5)turn(dx<0?1:-1)
  })
  function tap(event:MouseEvent){
    const book=current()
    if(book.flow==='y')return false
    const x=(event.clientX-host.getBoundingClientRect().left)/host.clientWidth
    if(x>=.3&&x<=.7)return false
    turn((x<.3?-1:1)*(book.flow==='vrl'?-1:1))
    return true
  }
  return {apply,flow,tap,convert}
}

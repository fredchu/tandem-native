import {Book,getS2T,type Item} from './upstream/src/reader/engine'
const host=document.querySelector('main')!,root=document.querySelector('article')!
let book:Book, loading=true,lastGood:any=null, previous=0
const post=(data:object)=>(window as any).webkit?.messageHandlers.reader.postMessage(data)
function currentPos(){
  if(loading||!host.isConnected||!host.clientWidth||!host.clientHeight)return lastGood
  const {item,ch}=book
  const {off,ctx,frac}=book.topPos()
  const sum=(chapters:Item['chapters'])=>chapters.reduce((a,c)=>a+(c.chars||0),0)
  const total=sum(item.chapters)
  const all=item.kind==='epub'&&total?Math.min(1,(sum(item.chapters.slice(0,ch))+frac*(item.chapters[ch]?.chars||0))/total):frac
  const p:any={ch,off,ctx,frac,all,at:Date.now()}
  if(item.audio){
    const i=book.topCue()
    if(i>=0){p.cue=i;p.sec=book.cues[i].start}
  }
  return lastGood=p
}
function applyFlow(){
  book.stopAnim()
  document.body.dataset.flow=book.flow='y'
  const vertical=[root,root.querySelector('p')||root].some(el=>getComputedStyle(el).writingMode.includes('vertical'))
  document.body.dataset.flow=book.flow=vertical?'vrl':'y'
  book.padCols()
  book.clip()
}
async function openAt(n:number,pos:any,anchor?:string){
  loading=true
  if(!await book.show(n)||!root.isConnected)return
  applyFlow()
  book.resetScroll()
  book.paintMarks()
  const cue=pos?.cue
  const range=cue!=null&&book.hasCue(cue)?book.highlight(cue):null
  if(anchor)document.getElementById(anchor)?.scrollIntoView()
  else if(pos?.off!=null)book.scrollToOff(pos.off)
  else if(range)book.scrollToRange(range,'center',false)
  else if(pos?.frac!=null)book.frac=pos.frac
  loading=false
  previous=book.frac
  post({ready:true,position:currentPos()})
}
function apply(style:any){
  const html=document.documentElement
  html.dataset.theme=style.theme
  for(const [key,value] of Object.entries({fs:style.fontSize+'px',lh:String(style.lineHeight),top:style.topInset+'px',bottom:style.bottomInset+'px'}))
    html.style.setProperty('--'+key,value)
  if(book&&!loading){const p=lastGood;applyFlow();if(p)book.scrollToOff(p.off)}
}
;(window as any).reader={
  async start(item:Item,marks:any[],pos:any,style?:any){
    loading=true
    if(style)apply(style)
    book=new Book(item,host,root,document.querySelector('#styles')!)
    book.marks=marks
    if(item.settings?.s2t??item.simplified)book.s2t=await getS2T()
    await book.loadCues()
    await openAt(Math.max(0,Math.min(pos?.ch??0,book.chapterCount-1)),pos)
  },
  go:openAt,apply,currentPos,
  sample(f:number){book.frac=f;return currentPos()}
}
host.addEventListener('scroll',()=>{
  if(loading)return
  const position=currentPos()
  if(!position)return
  const f=position.frac
  post({position,scroll:f<=0?'top':f>=.999?'bottom':f>previous?'down':'up'})
  previous=f
})
host.addEventListener('click',event=>{
  event.preventDefault()
  const el=event.target as HTMLElement
  const img=el.closest('img'),link=el.closest('a')
  if(img)post({image:img.src})
  else if(link)post({link:link.href})
  else post({blank:true})
})
host.addEventListener('error',e=>{if(e.target instanceof HTMLImageElement)e.target.classList.add('broken')},true)

import {typography} from './typography'
import {annotations} from './marks'
import {Book,getS2T,type Item} from './upstream/src/reader/engine'
import {listening} from './listen'
import {missing,sizes} from './api'
import {lead,onPage,startAt,topOff,topSound} from './lead'
import {ctxAt,rangeOf} from './upstream/src/reader/textindex'
const host=document.querySelector('main')!,root=document.querySelector('article')!
let book:Book, loading=true, lastGood:any=null, previous=0, length=0
let target:any=null, touched=false  // 使用者捲動前，版面一變就回到 target
let gone=-1  // 一打開就停在沒有本文的那一章：給一頁說明，別章照樣翻得到
let quiet=[NaN,NaN], spot=[0,0], size=[0,0], inner=[0,0], timer=0, turn=0
const voice=listening(host,{book:()=>book,loading:()=>loading,openAt,hush,pin,post:data=>post(data),arrived:()=>post({position:currentPos(),length})})
const sleep=(ms:number)=>new Promise(done=>setTimeout(done,ms))
const post=(data:object)=>(window as any).webkit?.messageHandlers.reader.postMessage(data)
const layout=typography(host,()=>book,jump,openAt,()=>loading,finished,settled,voice.cue)
let laterStyle:any, pending=false
function finished(){
  // 剛翻到新的一頁：先記下讀到哪，等一下圖到了要重排時才不會回到前一頁
  if(!loading&&measurable()&&!(Math.abs(host.scrollTop-quiet[0])<1&&Math.abs(host.scrollLeft-quiet[1])<1)){touched=true;currentPos();mark()}
  if(grown){grown=false;if(!loading)regrow()}
  if(laterStyle){const style=laterStyle;laterStyle=null;apply(style)}
  if(owed&&!loading){owed=false;layout.pagesUI.clear()}
  if(pending&&!loading){pending=false;restore()}
}
const marksUI=annotations(()=>book,post)
function overall(frac:number){
  const {item,ch}=book
  const sum=(chapters:Item['chapters'])=>chapters.reduce((a,c)=>a+(c.chars||0),0)
  const total=sum(item.chapters)
  return item.kind==='epub'&&total?Math.min(1,(sum(item.chapters.slice(0,ch))+frac*(item.chapters[ch]?.chars||0))/total):frac
}
// 畫面拆掉時內文卡還留著舊大小，要連視窗一起看，不然會量出錯的位置
const measurable=()=>host.isConnected&&innerWidth>0&&innerHeight>0&&host.clientWidth>0&&host.clientHeight>0
function currentPos(){
  if(loading||!measurable())return lastGood
  const {item,ch}=book
  // 雙欄重排後，原本那個字可能落在這一頁中間。人沒翻頁就還是記它，不然每收放一次就往回退
  const still=book.flow==='cols'&&Math.abs(host.scrollLeft-quiet[1])<1&&lastGood?.ch===ch&&lastGood.off!=null&&onPage(book,lastGood.off)
  const {frac}=book,off=still?lastGood.off:topOff(book),ctx=book.ix?ctxAt(book.ix,off):''
  spot=[host.scrollTop,host.scrollLeft]
  const all=overall(frac)
  const p:any={ch,off,ctx,frac,all,at:Date.now()}
  if(item.audio){
    const i=topSound(book,off)
    if(i>=0){p.cue=i;p.sec=book.cues[i].start}
  }
  return lastGood=p
}
function applyFlow(){
  book.stopAnim()
  document.body.dataset.flow=book.flow='y'
  const vertical=[root,root.querySelector('p')||root].some(el=>getComputedStyle(el).writingMode.includes('vertical'))
  document.body.dataset.flow=book.flow=layout.flow(vertical)
  book.padCols()
  book.clip()
}
// 程式自己捲的不算閱讀：記下捲到哪，等一下收到同一處的捲動事件就略過
function hush(){
  quiet=[host.scrollTop,host.scrollLeft]
  size=[host.clientWidth,host.clientHeight]
  inner=[root.offsetWidth,root.offsetHeight]
  previous=book.frac
  mark()
}
// 單欄翻頁：記下這一頁從哪一行（或哪張圖）開始。圖晚到、內文變高時照著它重排，第一行才不會換掉
let first:{k:number,img:number,scroll:number}|null=null,grown=false
function mark(){
  first=book.flow==='page'&&book.ix?.T.length?{...lead(root,book.ix),scroll:host.scrollTop}:null
}
function regrow(){
  if(layout.pagesUI.busy()){grown=true;return}
  if(!first||!touched||Math.abs(first.scroll-host.scrollTop)>1||voice.following())return restore()
  layout.pagesUI.schedule()
  startAt(book,first)
  pin()
  spot=[host.scrollTop,host.scrollLeft]
  hush()
  requestAnimationFrame(layout.pagesUI.prepare)
}
let found=true  // 上一次定位有沒有真的找到地方
function place(pos:any){
  const el=pos?.anchor&&root.querySelector(`[id="${CSS.escape(pos.anchor)}"]`)
  const range=pos?.cue!=null&&book.hasCue(pos.cue)?book.highlight(pos.cue):null
  if(el){
    const r=document.createRange()
    r.selectNodeContents(el)
    book.scrollToRange(r,'top',false)
  }
  else if(pos?.off!=null)book.scrollToOff(pos.off)
  else if(range)book.scrollToRange(range,'center',false)
  else if(pos?.frac!=null)book.frac=pos.frac
  else book.clip()  // 停在章首不動，但圖到了下緣要重算
  found=!pos||!!el||pos.off!=null||!!range||pos.frac!=null
  pin()
  spot=[host.scrollTop,host.scrollLeft]
  hush()
}
// 引擎用相對捲動。iOS 在同一幀剛重排時會把那段距離套用兩次，最後改用絕對位置蓋過去
function pin(){
  for(const axis of ['scrollTop','scrollLeft'] as const){
    const to=host[axis]
    if(!to)continue
    host[axis]=to-Math.sign(to)
    host[axis]=to
  }
}
// 知道寬高的圖先占好位置，字不用等圖。直排的圖同時受寬高限制，占的位置會不準，照舊等圖
function hold(root:HTMLElement){
  if(document.body.dataset.vertical==='on'||[root,root.querySelector('p')||root].some(el=>getComputedStyle(el).writingMode.includes('vertical')))return
  for(const img of root.querySelectorAll('img')){
    const size=sizes[img.getAttribute('src')??'']
    if(!size||img.naturalWidth||['width','height','srcset','style'].some(name=>img.hasAttribute(name)))continue
    img.setAttribute('width',String(size[0]))
    img.setAttribute('height',String(size[1]))
    img.dataset.held=''
  }
}
// 圖到了就拿掉占位，回到原本的排法。高度沒變，不必重新定位
for(const type of ['load','error'])document.addEventListener(type,event=>{
  const img=event.target
  if(!(img instanceof HTMLImageElement)||!('held' in img.dataset))return
  for(const name of ['width','height','data-held'])img.removeAttribute(name)
  if(type==='load')event.stopPropagation()
},true)
// 字出來之後才載占好位置的圖，從畫面附近開始。翻頁的預覽卡是複製品，要一起載
function loadHeld(){
  const mine=turn
  requestAnimationFrame(()=>requestAnimationFrame(()=>{
    if(mine!==turn)return
    const top=host.getBoundingClientRect().top
    const far=(img:Element)=>{const r=img.getBoundingClientRect();return r.bottom<top?top-r.bottom:Math.max(0,r.top-top)}
    const images=[...document.querySelectorAll<HTMLImageElement>('img[data-held]')].map(img=>({img,far:far(img)}))
    for(const {img} of images.sort((a,b)=>a.far-b.far))img.loading='eager'
  }))
}
// 內文的字型與不知道寬高的圖都在本機，等它們排好再定位，不然位置會被推走
function settled(root:HTMLElement){
  hold(root)
  root.offsetHeight  // 先排版，字體檔才會開始載，不然 ready 會以為不用等
  const images=[...root.querySelectorAll<HTMLImageElement>('img:not([data-held])')].map(img=>{
    img.loading='eager'
    return img.complete?null:new Promise(done=>{
      img.addEventListener('load',done,{once:true})
      img.addEventListener('error',done,{once:true})
    })
  })
  return Promise.race([Promise.all([document.fonts.ready,...images]),sleep(1000)])
}
// 還沒存進手機的章：抓的時候說一聲，抓不到就留在原來那章並說明，不留白頁
const note=document.querySelector<HTMLElement>('#note')!
let retry:(()=>void)|null=null
function say(text='',again:(()=>void)|null=null,wait=false){
  retry=again
  note.hidden=!text
  note.querySelector('p')!.textContent=text
  note.querySelector<HTMLElement>('[data-act=again]')!.hidden=!again
  note.querySelector<HTMLElement>('[data-act=close]')!.hidden=wait
}
function absent(n:number,broken:boolean,again?:()=>void){
  const name='「'+(book.item.chapters[n]?.title||'第 '+(n+1)+' 章')+'」'
  say(broken?name+'的內容打不開。':name+'還沒存進'+((window as any).device??'手機')+'，現在連不上。有網路時再試一次。',again)
}
const fetching=()=>say('正在抓這一章…',null,true)
note.addEventListener('click',event=>{
  const button=(event.target as HTMLElement).closest('button')
  if(!button)return
  const again=retry
  say()
  if(button.dataset.act==='again')again?.()
})
// 剛補到的圖重新載入。上下捲動時盯著眼前第一行字：它在內文裡的高度變了多少，就捲多少，字留在原位
let owed=false,line:Range|null=null,lineY=0
const late=new WeakSet<EventTarget>()
const lineAt=()=>line!.getBoundingClientRect().top-host.getBoundingClientRect().top+host.scrollTop
function watch(){
  line=null
  if(loading||!touched||book.flow!=='y'||!book.ix||!root.querySelector('img.broken'))return
  const off=Math.min(topOff(book),book.ix.T.length-1)
  line=rangeOf(book.ix,off,off+1)
  if(line)lineY=lineAt()
}
function keepLine(){
  const grown=line?.startContainer.isConnected?lineAt()-lineY:0
  if(Math.abs(grown)<1)return
  const from=host.scrollTop
  host.scrollTop+=grown
  lineY+=host.scrollTop-from  // 捲動只收整數，零頭留到下一張圖，不然圖一多就越差越遠
  hush()
}
// 圖的大小會比整張圖早到，畫面先撐開、載完才補捲，看起來就是跳開再跳回。等的時候先定住高度
const pinned=new WeakMap<HTMLImageElement,string>()
function unpin(img:HTMLImageElement){
  const height=pinned.get(img)
  if(height==null)return
  img.style.height=height
  pinned.delete(img)
}
function reload(img:HTMLImageElement,height=img.offsetHeight){
  const src=img.src
  if(!pinned.has(img))pinned.set(img,img.style.height)
  img.style.height=height+'px'
  img.onload=()=>{
    img.onload=null
    unpin(img)
    img.classList.remove('broken')
    keepLine()
  }
  // WebKit 記得這個元素上次失敗的網址，設同一個字串會直接報失敗、不來要檔。先拿掉才會忘記
  img.removeAttribute('src')
  img.src=src
}
function refill(){
  watch()
  // 高度先一次量完再動手，不然每張圖都要整篇重排一次
  for(const [img,height] of [...root.querySelectorAll('img')].map(img=>[img,img.offsetHeight] as const)){
    if(!img.src.startsWith('tandem:'))continue
    if(img.classList.contains('broken'))reload(img,height)
    else if(!img.complete)late.add(img)  // 檔案到之前就送出的請求，等一下可能才報失敗
  }
}
async function openAt(n:number,pos:any){
  layout.pagesUI.rest()
  loading=true
  voice.stop()  // 捲到一半就換章，不可以把新的一章帶走
  const mine=++turn
  say()
  const slow=setTimeout(()=>{if(mine===turn)fetching()},400)
  // 先在底下備好，到齊了才換上去。這段時間畫面還是原來那一章
  const slot=layout.pagesUI.load(n)
  try{
    // 滑過去的那一頁要連圖都到齊；其他時候字先出來，圖隨後補上
    await (layout.pagesUI.crossing()?slot.shown:slot.done)
    if(mine!==turn||!root.isConnected)return false
  }catch(error:any){
    if(mine!==turn)return false
    post({missed:n})  // 提早備章抓不到時 App 不出聲，人真的要去那章才算數
    if(book.ch<0||!root.childElementCount){
      if(error?.status!==410||gone===n)throw error
      gone=n
      return openAt(n,pos)
    }
    loading=false
    absent(n,error?.status===410,()=>void jump(n,pos))
    return false
  }finally{clearTimeout(slow)}
  say()
  layout.pagesUI.adopt(slot)
  applyFlow()
  book.resetScroll()
  marksUI.paint()
  length=book.ix?.T.length??0
  target=pos
  touched=false
  lastGood={...(pos??{frac:0}),ch:n,at:pos?.at??Date.now()}
  delete lastGood.anchor
  place(pos)
  loading=false
  loadHeld()
  if(owed){owed=false;refill()}
  again()
  voice.opened()
  requestAnimationFrame(layout.pagesUI.prepare)
  return true
}
// 內文剛變高、還沒輪到重排：先排回原位再記，不然會把擠上來的那一行記成讀到的位置
function catchUp(){
  const [w,h]=[root.offsetWidth,root.offsetHeight]
  if(loading||!measurable()||book.flow!=='page'||(w===inner[0]&&h===inner[1]))return
  inner=[w,h]
  regrow()
}
// 翻頁也要從眼前這一頁算起，不可以從還沒排好的位置算。要搶在翻頁的程式之前
for(const type of ['click','touchmove','touchend'])document.addEventListener(type,catchUp,{capture:true,passive:true})
function moved(){
  catchUp()
  const position=currentPos()
  mark()
  if(position)post({position,user:true})
}
// user＝這次移動算閱讀進度
async function jump(n:number,pos:any,anchor?:string|null,user=true){
  clearTimeout(timer)
  voice.stop()
  const to=anchor?{...pos,anchor}:pos
  if(n===book.ch&&!loading){
    if(!to)book.resetScroll()
    target=to
    touched=false
    place(to)
  }
  // 同一章也可能有兩個目的地。被後一次換章取代時，不能只憑章號判定已到達。
  else if(!await openAt(n,to))return false
  post({position:currentPos(),length,user})
  return found
}
// 目前的字，不帶聲音段落，免得重排時把底色畫到別句
const here=()=>({...lastGood,cue:null})
// 版面變了：還沒開始讀就回到原定位置，讀了就回到最後讀到的字
function restore(){
  if(layout.pagesUI.busy()){pending=true;return}
  layout.pagesUI.schedule()
  const p=touched?here():target,led=voice.following(),was=book.flow
  applyFlow()
  if(book.flow!==was)layout.pagesUI.clear()  // 視窗拉寬拉窄，單欄雙欄互換
  if(led&&voice.keep())return
  // 單欄翻頁只有高低變、字沒有重排（開關上下兩列）：這一頁留在原處，只重算下緣。換算成字再找回來，圖會被跳過
  if(touched&&first&&book.flow==='page'&&root.offsetWidth===inner[0]&&root.offsetHeight===inner[1]){
    host.scrollTop=spot[0]
    book.clip()
    hush()
  }else place(p)
  voice.check()
  requestAnimationFrame(layout.pagesUI.prepare)
}
// 排的時候附的字體檔還沒載好，字寬會變，載好再排一次。WebKit 不送 loadingdone，只能等 ready
function again(){
  if(document.fonts.status==='loading')void document.fonts.ready.then(()=>{if(!loading&&measurable())restore()})
}
let look='',inset=''
function apply(style:any){
  if(layout.pagesUI.busy()){laterStyle=style;return}
  const html=document.documentElement
  const edges=style.topInset+' '+style.bottomInset,moving=edges!==inset&&!!book&&!loading&&measurable()
  inset=edges
  // 剛翻完、剛捲完還沒記下的位置先記好，不然讓出空間後會回到前一頁
  if(moving&&!(Math.abs(host.scrollTop-quiet[0])<1&&Math.abs(host.scrollLeft-quiet[1])<1)&&(spot[0]!==host.scrollTop||spot[1]!==host.scrollLeft)){
    clearTimeout(timer)
    touched=true
    moved()
  }
  const edge=host.getBoundingClientRect().top
  html.dataset.theme=style.theme
  for(const [key,value] of Object.entries({fs:style.fontSize+'px',lh:String(style.lineHeight),top:style.topInset+'px',bottom:style.bottomInset+'px'}))
    html.style.setProperty('--'+key,value)
  // 上下捲動：卡的上緣移了多少就捲多少，眼前的字留在原位。本來就在最頂端的留在頂端
  if(moving&&book.flow==='y'&&host.scrollTop>0){
    host.scrollTop+=host.getBoundingClientRect().top-edge
    quiet=[host.scrollTop,host.scrollLeft]
    previous=book.frac
  }
  const next=style.fontSize+' '+style.lineHeight+' '+layout.apply(style.typography)
  if(book&&!loading&&next!==look){layout.pagesUI.clear();first=null;restore();again()}  // 字重排了，原處不算數
  look=next
}
;(window as any).reader={
  async start(item:Item,marks:any[],pos:any,style?:any,early=false){
    loading=true
    if(style)apply(style)
    // 預先備好的頁面剛放上畫面，大小要等一下才到
    for(let i=0;early&&i<50&&!measurable();i++)await sleep(10)
    gone=-1
    book=new Book(item,host,root,document.querySelector('#styles')!,null,n=>n===gone?missing:`/api/doc/${item.id}/${n}`)
    marksUI.setMarks(marks)
    if(item.settings?.s2t??item.simplified)book.s2t=await getS2T()
    await book.loadCues()
    if(await openAt(Math.max(0,Math.min(pos?.ch??0,book.chapterCount-1)),pos))post({position:currentPos(),length})
  },
  ...marksUI,...voice.api,
  convert:layout.convert,
  async jump(n:number,pos:any,anchor?:string|null,user=true){
    if(!pos&&!anchor&&await layout.pagesUI.go(n))return true
    return jump(n,pos,anchor,user)
  },
  apply,currentPos,absent,fetching,
  images(){
    // 正在翻頁或換章時不能動備好的頁，先記著，停下來再補
    if(!book||loading||layout.pagesUI.busy())owed=true
    else layout.pagesUI.clear()  // 備好的隔壁章可能也缺那張圖，重備
    refill()
  },
  sample(f:number){book.frac=f;return currentPos()}
}
host.addEventListener('scroll',()=>{
  // 大小剛變時的捲動是版面擠出來的，不是使用者
  if(loading||!measurable()||size[0]!==host.clientWidth||size[1]!==host.clientHeight)return
  if(voice.gliding())return
  if(Math.abs(host.scrollTop-quiet[0])<1&&Math.abs(host.scrollLeft-quiet[1])<1)return
  quiet=[NaN,NaN]
  touched=true
  watch()
  voice.scrolled()
  const f=book.frac
  post({all:overall(f),scroll:f<=0?'top':f>=.999?'bottom':f>previous?'down':'up'})
  previous=f
  clearTimeout(timer)
  timer=window.setTimeout(()=>{
    if(book.flow==='vrl')book.clip()
    moved()
  },150)
})
new ResizeObserver(()=>{
  const [w,h]=[host.clientWidth,host.clientHeight]
  if(loading||!measurable()||(w===size[0]&&h===size[1]))return
  const taller=w===size[0]&&h>size[1]&&size[1]>0,before=previous
  // 橫排只有高度變（工具列收放）時文字不會重排，不必動
  if(w===size[0]&&size[1]&&book.flow==='y')size=[w,h]
  else restore()
  // 卡變高，剩下的一次全露出來：不會有捲動事件，在這裡補說到底了
  if(!taller||before>=.999||book.frac<.999)return
  previous=1
  if(touched){
    post({all:overall(1),scroll:'bottom'})
    moved()
  }else post({position:currentPos()}) // 沒捲過，只更新畫面上的數字，不算閱讀
}).observe(host)
// 翻頁的上下界是照當時的排版算的。圖晚到、內文變高，就要重算，不然最後一行會被切半
new ResizeObserver(()=>{
  const [w,h]=[root.offsetWidth,root.offsetHeight]
  if(loading||!measurable()||book.flow==='y'||(w===inner[0]&&h===inner[1]))return
  inner=[w,h]
  regrow()
}).observe(root)
host.addEventListener('load',()=>{
  // 雙欄的圖晚到會多出或少掉幾欄，內文框大小卻不變，要在這裡重排
  if(!loading&&book.flow==='cols')return restore()
  if(!loading&&!(voice.following()&&voice.keep())&&!touched)place(target)
},true)
host.addEventListener('click',event=>{
  event.preventDefault()
  if(layout.pagesUI.crossing()){layout.tap(event);return}
  if(loading||getSelection()?.isCollapsed===false)return
  if(marksUI.tap(event))return
  const el=event.target as HTMLElement
  const img=el.closest('img'),link=el.closest('a')
  const href=link?.getAttribute('href')??''
  if(link?.hasAttribute('data-ch'))void jump(Number(link.getAttribute('data-ch')),null,href.slice(1))
  else if(href.startsWith('#')&&href.length>1)void jump(book.ch,here(),href.slice(1))
  else if(img)post({image:img.src})
  else if(/^(https?|mailto):/i.test(href))post({link:href})
  // 先後由協調者裁決：畫線 → 連結與圖片 → 翻頁的左右兩側 → 有聲音的句子 → 空白處
  else if(!layout.tap(event)&&!voice.tap(event))post({blank:true})
})
host.addEventListener('error',e=>{
  if(!(e.target instanceof HTMLImageElement))return
  unpin(e.target)
  e.target.classList.add('broken')
  if(late.delete(e.target))reload(e.target)
},true)

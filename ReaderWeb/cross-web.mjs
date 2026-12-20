// App 與真的網頁版互相接續：一邊讀到某一行、存進示範站，另一邊打開，量那一行停在哪。
// 示範站要附網頁版畫面：TANDEM_DIST=<網頁版的 dist> PORT=18895 Tools/demo/run.sh，再 PORT=18895 node cross-web.mjs
import {webkit} from 'playwright'
import {readFileSync} from 'node:fs'
const assets='../Packages/TandemKit/Sources/TandemKit/Reader/',read=n=>readFileSync(assets+n,'utf8')
const base='http://127.0.0.1:'+process.env.PORT
const browser=await webkit.launch(),viewport={width:390,height:700}
// 兩邊用同一把尺：整章的字從頭數，每一行從第幾個字到第幾個字、離卡片上緣多遠
const ruler=()=>{
  window.rows=()=>{
    const bk=document.querySelector('main .bk'),box=document.querySelector('main').getBoundingClientRect(),range=document.createRange(),out=[]
    const walker=document.createTreeWalker(bk,NodeFilter.SHOW_TEXT)
    let count=0
    for(let n;n=walker.nextNode();)for(let k=0;k<n.length;k++){
      if(!n.data[k].trim())continue
      const at=count++
      range.setStart(n,k);range.setEnd(n,k+1)
      const r=range.getBoundingClientRect()
      if(!r.width)continue
      const last=out.at(-1),top=r.top-box.top
      if(last&&Math.abs(last.top-top)<4){last.to=at;last.right=r.right;last.text+=n.data[k]}
      else out.push({from:at,to:at,top,bottom:r.bottom-box.top,right:r.right,text:n.data[k],half:box.left+box.width/2})
    }
    return out
  }
  window.asked=()=>{const l=rows().find(r=>r.top<=24&&r.bottom>24);return l&&{...l,short:l.right<l.half}}
  // 那一行的開頭，現在在第幾行；問的那一點壓在第幾行（壓在空白就算下一行）
  window.where=({from,to})=>{
    const all=rows(),line=all.findIndex(r=>r.to>=from),end=all.findIndex(r=>r.to>=to),now=all.findIndex(r=>r.bottom>24)
    return {off:now-line,tail:now-end,top:Math.round(all[line].top),height:all[line].bottom-all[line].top}
  }
}
// 兩邊的卡片寬度不同，斷行就不同。WIDTH=366 時 App 跟網頁版斷在同樣的地方
const app=await browser.newPage({viewport:{width:Number(process.env.WIDTH||390),height:700}})
await app.route('**/*',r=>r.request().url().startsWith(base+'/api/')?r.continue():r.abort())
await app.goto(base+'/api/library')
await app.setContent(read('index.html').replace(/<script.*?<\/script>/g,'').replace('<link rel="stylesheet" href="reader.css">','<style>'+read('reader.css')+'</style>'))
await app.exposeFunction('localRead',async path=>(await fetch(base+path)).text())
await app.evaluate(()=>{window.fetch=async path=>new Response(await window.localRead(path))})
await app.evaluate(read('reader.js'))
await app.evaluate(ruler)
const wait=ms=>new Promise(done=>setTimeout(done,ms))
async function web(id){
  const context=await browser.newContext({viewport}),p=await context.newPage()
  // 只准連示範站
  await p.route('**/*',r=>r.request().url().startsWith(base+'/')?r.continue():r.abort())
  await p.goto(base+'/#/r/'+id)
  await p.waitForFunction(()=>document.querySelector('main .bk')?.textContent.trim()&&document.querySelector('main').getAttribute('aria-busy')!=='true')
  await p.evaluate(()=>document.fonts.ready)
  await wait(400)
  await p.evaluate(ruler)
  return {p,context}
}
const get=async id=>(await fetch(base+'/api/progress/'+id)).json()
const {items}=await (await fetch(base+'/api/library')).json()
const pick={文章:x=>x.kind==='md'&&!x.simplified&&x.title.includes('清晨散步'),簡體:x=>x.simplified,雙語:x=>x.bilingual,有聲書:x=>x.kind==='epub'&&x.audio}
let worst=0
const show=(way,name,list)=>{
  for(const kind of ['短行','長行']){
    const some=list.filter(r=>r.short===(kind==='短行')),count={}
    for(const r of some)count[r.off]=(count[r.off]??0)+1
    for(const r of some)worst=Math.max(worst,Math.abs(r.off))
    if(some.length)console.log(way,name,kind,some.length,'次，偏幾行：',JSON.stringify(count),'，那一行離上緣',Math.min(...some.map(r=>r.top)),'～',Math.max(...some.map(r=>r.top)))
  }
  for(const r of list)if(r.off)console.log('   ',r.short?'短':'長',r.text.slice(0,16),'行首偏',r.off,'行尾偏',r.tail,'離上緣',r.top)
}
for(const [name,match] of Object.entries(pick)){
  const id=items.find(match).id,item=await (await fetch(base+'/api/item/'+id)).json()
  const begin=pos=>app.evaluate(([item,pos])=>reader.start(item,[],pos,{theme:'day',fontSize:17,lineHeight:1.85,topInset:0,bottomInset:0,typography:{font:'sans',layout:'scroll'}}),[item,pos])
  await begin(null)
  const spots=[],count={true:0,false:0}
  for(let y=30;y<4000&&(count.true<10||count.false<4);y+=29){
    const at=await app.evaluate(async y=>{
      const main=document.querySelector('main')
      main.scrollTop=y
      await new Promise(done=>setTimeout(done,220))
      return {line:asked(),pos:reader.currentPos(),end:main.scrollTop>main.scrollHeight-main.clientHeight-40}
    },y)
    if(at.end)break
    if(!at.line||count[at.line.short]>=(at.line.short?10:4))continue
    count[at.line.short]++
    spots.push(at)
  }
  const there=[],back=[]
  for(const {line,pos} of spots){
    const sent=await fetch(base+'/api/progress/'+id,{method:'PUT',headers:{'content-type':'application/json'},body:JSON.stringify({...pos,at:Date.now()})})
    if(!sent.ok)throw Error('存不進去 '+sent.status)
    const {p,context}=await web(id)
    there.push({...line,...await p.evaluate(from=>where(from),line)})
    await context.close()
  }
  show('App 存、網頁版開',name,there)
  // 反過來：網頁版捲到同樣那幾行，讓它自己存
  const {p,context}=await web(id)
  for(const {line} of spots){
    const before=(await get(id)).at
    const mine=await p.evaluate(async from=>{
      const main=document.querySelector('main'),l=rows().find(r=>r.to>=from)
      main.scrollTop+=l.top-12
      main.dispatchEvent(new Event('touchmove',{bubbles:true}))
      main.scrollTop-=2
      await new Promise(done=>setTimeout(done,1300))
      return asked()
    },line.from)
    const pos=await get(id)
    if(pos.at===before)throw Error('網頁版沒有存')
    if(!mine)continue
    await begin(pos)
    await wait(80)
    back.push({...mine,...await app.evaluate(from=>where(from),mine)})
  }
  await context.close()
  show('網頁版存、App 開',name,back)
}
console.log('最多偏',worst,'行')
await browser.close()

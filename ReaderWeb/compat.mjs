// App 的閱讀器跟真的網頁版互相接續：全部內容來回都要停在同一行，畫線的文字要完全相同。
// 先開示範站：TANDEM_DIST=<網頁版打包好的資料夾> PORT=18796 Tools/demo/run.sh，再跑 PORT=18796 node compat.mjs
import {webkit} from 'playwright'
import {readFileSync} from 'node:fs'
import {randomUUID} from 'node:crypto'
const base='http://127.0.0.1:'+Number(process.env.PORT||18796)
const assets='../Packages/TandemKit/Sources/TandemKit/Reader/'
const read=name=>readFileSync(assets+name,'utf8')
const json=async(path,options)=>(await fetch(base+path,options)).json()
const send=(method,path,body)=>json(path,{method,headers:{'content-type':'application/json'},body:JSON.stringify(body)})
const bad=[]
let places=0,exact=0,marks=0
async function appPage(browser){
  const p=await browser.newPage({viewport:{width:390,height:650}})
  await p.goto(base+'/api/library')
  await p.setContent(read('index.html').replace(/<script.*?<\/script>/g,'').replace('<link rel="stylesheet" href="reader.css">','<style>'+read('reader.css')+'</style>'))
  // 內文不准自己連網，由外面代抓，跟 App 一樣
  await p.exposeFunction('localRead',async path=>(await fetch(base+path)).text())
  await p.evaluate(()=>{window.fetch=async path=>new Response(await window.localRead(path))})
  await p.evaluate(read('reader.js'))
  return p
}
const app=(p,item,list,pos)=>p.evaluate(async([item,list,pos])=>{
  await reader.start(item,list,pos)
  await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)))
  const m=document.querySelector('main')
  const end=m.scrollTop+m.clientHeight>=m.scrollHeight-2&&Math.abs(m.scrollLeft)+m.clientWidth>=m.scrollWidth-2
  return {...reader.currentPos(),end}
},[item,list,pos])
async function webPage(browser,id){
  const context=await browser.newContext({viewport:{width:390,height:844},hasTouch:true})
  const p=await context.newPage()
  await p.goto(base+'/#/r/'+id)
  await p.waitForFunction(()=>document.querySelector('main.card')?.getAttribute('aria-busy')==='false'&&document.querySelector('main.card').textContent.trim(),null,{timeout:20000})
  await p.waitForTimeout(700)
  return p
}
// 手指碰一下再停住，網頁版就會把現在的位置存到伺服器。f：先捲到幾成
async function webSave(p,id,f){
  const before=(await json('/api/progress/'+id)).at??0
  const end=await p.evaluate(f=>{
    const m=document.querySelector('main.card')
    m.dispatchEvent(new Event('touchmove',{bubbles:true}))
    if(f!=null){
      m.scrollTop=f*(m.scrollHeight-m.clientHeight)
      if(m.scrollWidth>m.clientWidth+2)m.scrollLeft=-f*(m.scrollWidth-m.clientWidth)
    }
    m.dispatchEvent(new Event('scroll'))
    return m.scrollTop+m.clientHeight>=m.scrollHeight-2&&Math.abs(m.scrollLeft)+m.clientWidth>=m.scrollWidth-2
  },f)
  for(let i=0;i<60;i++){
    const now=await json('/api/progress/'+id)
    if(now.at>before)return {...now,end}
    await new Promise(done=>setTimeout(done,100))
  }
  throw Error('網頁版沒有存位置')
}
// 兩邊版面寬度不同，同一個字會落在不同的行首，差不到一行（40 字）就是同一行
function same(title,way,from,to){
  places++
  if(from.ch===to.ch&&from.off===to.off)exact++
  if(from.ch!==to.ch||(Math.abs(from.off-to.off)>40&&!(to.end&&to.off<from.off)))bad.push({title,way,from,to})
}
const pickText=k=>{
  const root=document.querySelector('main article')??document.querySelector('main.card')
  const walk=document.createTreeWalker(root,NodeFilter.SHOW_TEXT),nodes=[]
  for(let n;n=walk.nextNode();)if(n.data.trim().length>=10&&n.parentElement.closest('p')&&n.parentElement.getClientRects().length)nodes.push(n)
  const node=nodes[Math.floor(k*(nodes.length-1))],from=node.data.length-node.data.trimStart().length
  const r=new Range()
  r.setStart(node,from+1)
  r.setEnd(node,from+8)
  node.parentElement.scrollIntoView({block:'center'})
  getSelection().removeAllRanges()
  getSelection().addRange(r)
  return r.toString()
}
// 畫面上真的標出來的字。引擎會把句尾標點一起包進來
const painted=()=>[...(CSS.highlights.get('mark')??[])].map(r=>r.toString()).sort()
async function check(browser,entry){
  const id=entry.id,item=await json('/api/item/'+id),title=item.title
  for(const m of await json('/api/marks/'+id))await fetch(base+'/api/marks/'+m.id,{method:'DELETE'}) // 上次中斷留下的
  const p=await appPage(browser)
  const last=Math.max(0,(item.chapters?.length??1)-1)
  for(const [ch,f] of [[0,.3],[last,.7]]){
    await app(p,item,[],{ch,frac:f})
    const here=await p.evaluate(()=>reader.currentPos())
    here.at=Date.now()
    await send('PUT','/api/progress/'+id,here)
    const w=await webPage(browser,id)
    same(title,'App 讀到，網頁接著',here,await webSave(w,id))
    const there=await webSave(w,id,f===.3?.55:.2)
    same(title,'網頁讀到，App 接著',there,await app(p,item,[],there))
    await w.context().close()
  }
  // 畫線：App 畫的，網頁要標出同樣的字；網頁畫的，App 要標出同樣的字
  await app(p,item,[],{ch:0,frac:0})
  const text=await p.evaluate(pickText,.2)
  const chosen=await p.evaluate(()=>reader.selection())
  const mine={id:randomUUID(),item:id,color:'line',note:null,updated:Date.now(),...chosen}
  await send('POST','/api/marks',mine)
  await send('PUT','/api/progress/'+id,{ch:0,off:0,frac:0,at:Date.now()+1})
  const w=await webPage(browser,id)
  const seen=await w.evaluate(painted)
  await app(p,item,[mine],{ch:0,frac:0})
  const drawn=await p.evaluate(painted)
  marks++
  if(chosen.quote!==text.trim()||drawn.length!==1||!drawn[0].startsWith(text)||seen.join('|')!==drawn.join('|'))bad.push({title,way:'App 畫線，網頁看',text,quote:chosen.quote,drawn,seen})
  const other=await w.evaluate(pickText,.6)
  await w.getByRole('button',{name:'畫線',exact:true}).first().click()
  await w.waitForTimeout(500)
  const shown=await w.evaluate(painted)
  const all=await json('/api/marks/'+id)
  const theirs=all.find(m=>m.id!==mine.id&&m.quote===other.trim())
  await app(p,item,all,{ch:0,frac:0})
  const back=await p.evaluate(painted)
  marks++
  if(!theirs||back.length!==2||shown.join('|')!==back.join('|'))bad.push({title,way:'網頁畫線，App 看',other,theirs,shown,back})
  for(const m of all)await fetch(base+'/api/marks/'+m.id,{method:'DELETE'})
  await w.context().close()
  await p.close()
}
const {items}=await json('/api/library'),queue=items.filter(x=>!process.env.ONLY||x.title.includes(process.env.ONLY))
const total=queue.length
await Promise.all([1,2].map(async()=>{
  for(let x;x=queue.shift();){
    const browser=await webkit.launch() // 一項一個，共用的話開過的頁面會占住連線，後面全部卡住
    await check(browser,x).catch(error=>bad.push({title:x.title,way:'中斷',error:String(error).slice(0,300)}))
    await browser.close()
  }
}))
console.log(`${total} 項，位置 ${places} 次（同一個字 ${exact}，其餘同一行），畫線 ${marks} 次，不符 ${bad.length}`)
for(const b of bad)console.log(JSON.stringify(b))
process.exit(bad.length?1:0)

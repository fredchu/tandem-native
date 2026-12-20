// App 與網頁版在五類示範內容、各十個位置，記下的位置差在哪。PORT=18791 node same-as-web.mjs
import {webkit} from 'playwright'
import {readFileSync} from 'node:fs'
const assets='../Packages/TandemKit/Sources/TandemKit/Reader/',read=n=>readFileSync(assets+n,'utf8')
const base='http://127.0.0.1:'+Number(process.env.PORT||18768)
const browser=await webkit.launch()
async function page(script){
  const p=await browser.newPage({viewport:{width:390,height:650}})
  await p.route('**/*',r=>r.request().url().startsWith(base+'/api/')?r.continue():r.abort())
  await p.goto(base+'/api/library')
  await p.setContent(read('index.html').replace(/<script.*?<\/script>/g,'').replace('<link rel="stylesheet" href="reader.css">','<style>'+read('reader.css')+'</style>'))
  await p.exposeFunction('localRead',async path=>(await fetch(base+path)).text())
  await p.evaluate(()=>{window.fetch=async path=>new Response(await window.localRead(path))})
  await p.evaluate(script)
  return p
}
const a=await page(read('reader.js')),b=await page(readFileSync('../build/reference.js','utf8'))
const {items}=await (await fetch(base+'/api/library')).json()
let same=0
for(const [name,test] of Object.entries({文章:x=>x.kind==='md'&&!x.simplified,有聲書:x=>x.kind==='epub'&&x.audio,直排:x=>x.title.includes('直排'),雙語:x=>x.bilingual,簡體:x=>x.simplified})){
  const item=await (await fetch(base+'/api/item/'+items.find(test).id)).json()
  for(const p of [a,b])await p.evaluate(item=>window.reader.start(item,[],null),item)
  for(const p of [a,b])await p.evaluate(async()=>{await document.fonts.ready;await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)))})
  for(let i=0;i<10;i++){
    const [x,y]=await Promise.all([a,b].map(p=>p.evaluate(i=>reader.sample(i/10),i)))
    // 在網頁版那邊量：離上緣 24 點壓在哪一行，那一行有沒有蓋到正中間
    const line=await b.evaluate(()=>{
      const main=document.querySelector('main'),box=main.getBoundingClientRect(),range=document.createRange()
      const y=Math.max(box.top+24,main.querySelector('.bk').getBoundingClientRect().top+8),rows=[]
      const walker=document.createTreeWalker(main.querySelector('.bk'),NodeFilter.SHOW_TEXT)
      for(let n;n=walker.nextNode();){if(!n.data.trim())continue;range.selectNodeContents(n);for(const r of range.getClientRects())if(r.top<=y&&r.bottom>y)rows.push(r)}
      return rows.length?(Math.max(...rows.map(r=>r.right))<box.left+box.width/2?'短行':'長行'):'空白'
    })
    if(x.off===y.off&&x.ctx===y.ctx)same++
    else console.log(name,'第',i,'處',line,'App',x.off,x.ctx,'網頁版',y.off,y.ctx)
  }
}
console.log('一樣',same,'處')
await browser.close()

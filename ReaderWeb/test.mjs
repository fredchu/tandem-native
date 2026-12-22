import {webkit} from 'playwright'
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {createServer} from 'node:http'
import {crc32,deflateSync} from 'node:zlib'
import {slowBook,cuts,lines,linesThenTap,stopped} from './cut.mjs'
const assets='../Packages/TandemKit/Sources/TandemKit/Reader/'
const base='http://127.0.0.1:'+Number(process.env.PORT||18768)
const read=name=>readFileSync(assets+name,'utf8')
async function page(t,script,open=false){  // open：拿掉安全限制，才載得到測試用的樣式檔與圖
  const browser=await webkit.launch()
  t.after(()=>browser.close())
  const p=await browser.newPage({viewport:{width:390,height:650}})
  await p.route('**/*',r=>r.request().url().startsWith(base+'/api/')?r.continue():r.abort())
  await p.goto(base+'/api/library')
  await p.setContent(read('index.html').replace(/<script.*?<\/script>/g,'').replace(open?/<meta http-equiv.*?>/:'','').replace('<link rel="stylesheet" href="reader.css">','<style>'+read('reader.css')+'</style>'))
  await p.exposeFunction('localRead',async path=>{
    if(!path.startsWith('/api/'))throw Error('非本機路徑')
    return (await fetch(base+path)).text()
  })
  await p.evaluate(()=>{window.fetch=async path=>new Response(await window.localRead(path))})
  await p.evaluate(script)
  return p
}
test('webViewMakesNoNetworkRequests',async t=>{
  const p=await page(t,read('reader.js'))
  const urls=[]
  p.on('request',r=>urls.push(r.url()))
  await p.evaluate(()=>{
    document.querySelector('.bk').innerHTML='<style>@import "https://example.invalid/x";</style><img src="https://example.invalid/z" onerror="window.bad=1"><script>window.bad=1</script>'
    const s=document.createElement('script')
    s.textContent='window.bad=1'
    document.body.append(s)
  })
  await p.waitForTimeout(250)
  assert.deepEqual(urls,[])
  assert.equal(await p.evaluate(()=>window.bad),undefined)
})
test('五類示範內容各十個位置',async t=>{
  const a=await page(t,read('reader.js'))
  const b=await page(t,readFileSync('../build/reference.js','utf8'))
  const {items}=await (await fetch(base+'/api/library')).json()
  for(const test of [x=>x.kind==='md'&&!x.simplified,x=>x.kind==='epub'&&x.audio,x=>x.title.includes('直排'),x=>x.bilingual,x=>x.simplified]){
    const item=await (await fetch(base+'/api/item/'+items.find(test).id)).json()
    for(const p of [a,b])await p.evaluate(item=>window.reader.start(item,[],null),item)
    await Promise.all([a,b].map(p=>p.evaluate(async()=>{await document.fonts.ready; await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)))})))
    for(let i=0;i<10;i++){
      const [x,y]=await Promise.all([a,b].map(p=>p.evaluate(i=>window.reader.sample(i/10),i)))
      // 網頁版問的是那一行正中間。那一行短到蓋不到正中間時，它會答成下一段。在網頁版的畫面上量：是短行，就一定要答那一行的開頭
      const short=await b.evaluate(()=>{
        const main=document.querySelector('main'),box=main.getBoundingClientRect(),bk=main.querySelector('.bk'),range=document.createRange()
        if(document.body.dataset.flow==='vrl')return null
        const y=Math.max(box.top+24,bk.getBoundingClientRect().top+8),walker=document.createTreeWalker(bk,NodeFilter.SHOW_TEXT),on=[]
        for(let n;n=walker.nextNode();)for(let k=0;k<n.length;k++){
          range.setStart(n,k);range.setEnd(n,k+1)
          const r=range.getBoundingClientRect()
          if(r.width&&r.top<=y&&r.bottom>y)on.push({right:r.right,text:n.data.slice(k,k+24).trim()})
        }
        return on.length&&Math.max(...on.map(r=>r.right))<box.left+box.width/2?on[0].text:null
      })
      if(short===null)for(const k of ['ch','off','ctx'])assert.deepEqual(x[k],y[k],JSON.stringify({title:item.title,i,x,y}))
      else assert.ok(x.ch===y.ch&&x.ctx===short&&x.off<y.off,JSON.stringify({title:item.title,i,short,x,y}))
      assert.ok(typeof x.ctx==="string" && Math.abs(x.all-y.all)<.001)
    }
  }
})

test('畫線範圍與網頁版一致', async t=>{
  const app=await page(t,read('reader.js'))
  const web=await page(t,readFileSync('../build/reference.js','utf8'))
  const {items}=await (await fetch(base+'/api/library')).json()
  for(const match of [x=>x.simplified,x=>x.kind==='epub'&&!x.imageBook,x=>x.kind==='md'&&!x.simplified]){
    const item=await (await fetch(base+'/api/item/'+items.find(match).id)).json()
    const quotes=[]
    for(const s2t of [false,true]){
      item.settings={s2t}
      const results=await Promise.all([app,web].map(p=>p.evaluate(async item=>{
        await reader.start(item,[],null)
        const walker=document.createTreeWalker(document.querySelector('article'),NodeFilter.SHOW_TEXT)
        let node
        while(node=walker.nextNode())if(node.length>=10&&node.parentElement.closest('p'))break
        const r=new Range()
        r.setStart(node,1)
        r.setEnd(node,9)
        getSelection().removeAllRanges()
        getSelection().addRange(r)
        return reader.selection()
      },item)))
      assert.deepEqual(results[0],results[1])
      assert.ok(results[0].quote.length)
      quotes.push(results[0].quote)
      const painted=await app.evaluate(mark=>{
        getSelection().removeAllRanges()
        reader.setMarks([{...mark,id:'a',note:'藍'}])
        const range=[...CSS.highlights.get('note')][0]
        const box=range.getClientRects()[0]
        const id=reader.markAt(box.left+box.width/2,box.top+box.height/2)
        const text=[...CSS.highlights.get('mark')][0].toString()
        reader.setMarks([])
        return [text.trim(),id,CSS.highlights.get('note').size]
      },results[0])
      assert.deepEqual(painted,[results[0].quote,'a',0])
    }
    if(item.simplified)assert.notEqual(...quotes)
  }
})

test('五色與排版設定可即時切換',async t=>{
  const p=await page(t,read('reader.js'))
  const {items}=await (await fetch(base+'/api/library')).json()
  const item=await (await fetch(base+'/api/item/'+items.find(x=>x.simplified).id)).json()
  await p.evaluate(item=>reader.start({...item,settings:{s2t:false}},[],null),item)
  const before=await p.locator('article').innerText()
  const colors=[]
  for(const theme of ['cassette','night','kraft','ink','navy']){
    colors.push(await p.evaluate(theme=>{
      reader.apply({theme,fontSize:20,lineHeight:2,topInset:0,bottomInset:0,
        typography:{font:'serif',align:'justify',layout:'pages',vertical:'off',bilingual:'zh'}})
      return getComputedStyle(document.querySelector('main')).backgroundColor
    },theme))
  }
  assert.equal(new Set(colors).size,5)
  assert.deepEqual(await p.evaluate(()=>{
    const s=getComputedStyle(document.querySelector('article p'))
    return [document.body.dataset.flow,s.textAlign,s.lineHeight,document.body.dataset.bi,s.fontFamily.includes('Songti')]
  }),['page','justify','40px','zh',true])
  await p.mouse.click(350,300)
  await p.waitForFunction(()=>document.querySelector('main').scrollTop>0,null,{timeout:3000})
  await p.evaluate(()=>reader.convert(true))
  assert.notEqual(await p.locator('article').innerText(),before)
  await p.evaluate(()=>reader.convert(false))
  assert.equal(await p.locator('article').innerText(),before)
  await p.evaluate(()=>reader.apply({theme:'night',fontSize:18,lineHeight:1.8,topInset:0,bottomInset:0,typography:{vertical:'on',font:'kai'}}))
  assert.equal(await p.locator('body').getAttribute('data-flow'),'vrl')
})

test('字體檔晚到，翻頁的頁數、位置和遮罩還是對的',async t=>{
  const browser=await webkit.launch()
  t.after(()=>browser.close())
  const p=await browser.newPage({viewport:{width:390,height:650}})
  let late=0
  await p.route('http://reader.test/**',async r=>{
    const path=new URL(r.request().url()).pathname.slice(1)
    if(path.startsWith('api/'))return r.fulfill({json:{html:Array.from({length:120},(_,i)=>`<p>第${i}段 ${'The quick brown fox jumps over the lazy dog and 清晨的河岸 wakes up. '.repeat(i%4+1)}</p>`).join('')}})
    if(path.endsWith('.woff2')){
      late++
      await new Promise(done=>setTimeout(done,1500))  // 比開文章最多等的一秒還久
    }
    const body=readFileSync(assets+path)
    await r.fulfill({body:path==='index.html'?body.toString().replace(/<meta http-equiv.*?>/,''):body,
      contentType:{html:'text/html',css:'text/css',js:'text/javascript'}[path.split('.').pop()]??'font/woff2'})
  })
  await p.goto('http://reader.test/index.html')
  const style=lineHeight=>({theme:'night',fontSize:17,lineHeight,topInset:0,bottomInset:0,typography:{font:'serif',layout:'pages'}})
  const see=()=>p.evaluate(async()=>{
    await new Promise(done=>setTimeout(done,300))
    const m=document.querySelector('main')
    return [m.scrollHeight,m.scrollTop,document.querySelector('article').style.clipPath]
  })
  const item={id:'a',kind:'md',title:'',chapters:[{title:'',chars:1}]}
  await p.evaluate(([item,style])=>reader.start(item,[],{ch:0,off:5000},style),[item,style(1.85)])
  const early=await see()
  assert.equal(await p.evaluate(()=>document.fonts.status),'loading')
  await p.waitForFunction(()=>document.fonts.status==='loaded')
  const settled=await see()
  assert.ok(late>0)
  assert.notEqual(settled[0],early[0])
  await p.evaluate(style=>reader.apply(style),style(2))
  await p.evaluate(style=>reader.apply(style),style(1.85))
  assert.deepEqual(await see(),settled)
})

async function paged(t){
  const p=await page(t,read('reader.js'))
  await p.evaluate(async()=>{
    const html=Array.from({length:240},(_,i)=>'<p>第'+i+'段，清晨的河岸有鳥兒飛過。</p>').join('')
    window.fetch=async()=>new Response(JSON.stringify({html}))
    const style={theme:'day',fontSize:17,lineHeight:1.85,topInset:0,bottomInset:0,typography:{layout:'pages'}}
    await reader.start({id:'a',kind:'md',chapters:[{chars:5000}]},[],null,style)
    const m=document.querySelector('main')
    window.drag=(type,x)=>m.dispatchEvent(Object.assign(new Event('touch'+type),{
      touches:[{clientX:x,clientY:210}],changedTouches:[{clientX:x,clientY:210}]}))
    window.next=()=>m.dispatchEvent(new MouseEvent('click',{clientX:360,clientY:250}))
    window.resizeCard=()=>reader.apply({...style,topInset:55})
  })
  return p
}
test('單欄拖動同時露出兩頁，未過門檻放開彈回',async t=>{
  const p=await paged(t)
  await p.evaluate(()=>{drag('start',250);drag('move',190)})
  await p.waitForTimeout(180)
  const xs=await p.evaluate(()=>[...document.querySelectorAll('.card')].map(m=>Math.round(m.getBoundingClientRect().left)).sort((a,b)=>a-b))
  await p.evaluate(()=>drag('end',190))
  await p.waitForTimeout(350)
  assert.equal(await p.evaluate(()=>document.querySelector('main').scrollTop),0)
  assert.deepEqual(xs,[-60,330])
})
test('單欄動畫期間不重排，結束才套用工具列高度',async t=>{
  const p=await paged(t)
  await p.evaluate(()=>{
    window.changes=0
    new MutationObserver(list=>changes+=list.length).observe(document.body,{attributes:true,attributeFilter:['data-flow']})
    next()
    queueMicrotask(()=>{changes=0; resizeCard()})
  })
  await p.waitForTimeout(65)
  const mid=await p.evaluate(()=>[changes,document.querySelector('main').clientHeight])
  await p.waitForTimeout(350)
  assert.equal(await p.evaluate(()=>document.querySelector('main').clientHeight),595)
  assert.deepEqual(mid,[0,650])
})
test('連點三次與分開翻三次位置相同',async t=>{
  const p=await paged(t)
  const top=()=>p.evaluate(()=>document.querySelector('main').scrollTop)
  await p.evaluate(()=>{next();next();next()})
  await p.waitForTimeout(400)
  const rapid=await top()
  await p.evaluate(()=>reader.jump(0,null))
  let last=0
  for(let i=0;i<3;i++){
    await p.evaluate(()=>next())
    await p.waitForTimeout(350)
    const y=await top()
    assert.ok(y>last)
    last=y
  }
  assert.equal(rapid,last)
})
test('連續快滑三次，短距離有速度也翻頁，取消手勢不翻',async t=>{
  const p=await paged(t)
  const y=()=>p.evaluate(()=>document.querySelector('main').scrollTop)
  await p.evaluate(()=>{
    for(let i=0;i<3;i++){drag('start',210);drag('move',190);drag('end',180)}
  })
  await p.waitForTimeout(400)
  const rapid=await y()
  await p.evaluate(()=>{drag('start',260);drag('move',50);drag('cancel',50)})
  await p.waitForTimeout(350)
  assert.equal(await y(),rapid)
  await p.evaluate(()=>reader.jump(0,null))
  await p.emulateMedia({reducedMotion:'reduce'})
  await p.evaluate(()=>{next();next();next()})
  assert.equal(await p.evaluate(()=>document.getAnimations().length),0)
  assert.ok(rapid>0)
  assert.equal(await y(),rapid)
})
test('單欄跨章來回，第一頁再往右仍留在原章',async t=>{
  const p=await paged(t)
  await p.evaluate(async()=>{
    window.fetch=async path=>new Response(JSON.stringify({styles:[],bodyClass:'',inline:'',html:'<p>第'+path.split('/').pop()+'章</p>'}))
    await reader.start({id:'b',kind:'epub',chapters:[{chars:3},{chars:3}]},[],null)
  })
  for(const [x,ch] of [[40,0],[350,1],[40,0]]){
    await p.evaluate(x=>document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:x,clientY:250})),x)
    await p.waitForTimeout(450)
    assert.equal(await p.evaluate(()=>reader.currentPos().ch),ch)
    assert.equal(await p.locator('main article').first().textContent(),'第'+ch+'章')
  }
})
test('各頁都顯示完整行，最後一段也讀得到',async t=>{
  const p=await paged(t)
  const result=await p.evaluate(async()=>{
    const m=document.querySelector('main'),a=m.querySelector('article')
    const seen=new Set(),cut=[]
    for(let i=0;i<30;i++){
      const y=a.getBoundingClientRect().top
      const edges=[...a.style.clipPath.matchAll(/ (-?[\d.]+)px/g)].map(x=>Number(x[1])+y)
      if(edges.length!==4)throw Error(a.style.clipPath)
      for(const para of a.querySelectorAll('p')){
        const r=document.createRange()
        r.selectNodeContents(para)
        const box=r.getBoundingClientRect()
        if(box.bottom<=edges[0]+1||box.top>=edges[2]-1)continue
        if(box.top<edges[0]-1||box.bottom>edges[2]+1)cut.push(para.textContent)
        seen.add(para.textContent)
      }
      if(m.scrollTop>=m.scrollHeight-m.clientHeight-2)break
      next()
      await new Promise(d=>setTimeout(d,300))
    }
    return [seen.size,cut]
  })
  assert.deepEqual(result,[240,[]])
})
test('拖曳時畫線跟著相鄰頁，取消後只留原本的範圍',async t=>{
  const p=await paged(t)
  const result=await p.evaluate(async()=>{
    const node=document.querySelector('main p:nth-child(15)').firstChild
    const range=document.createRange()
    range.selectNodeContents(node)
    getSelection().addRange(range)
    const mark=reader.selection()
    getSelection().removeAllRanges()
    reader.setMarks([{...mark,id:'only'}])
    const marks=()=>[...CSS.highlights.get('mark')].map(r=>r.toString())
    const before=marks()
    drag('start',280);drag('move',100)
    const during=marks()
    drag('cancel',100)
    await new Promise(d=>setTimeout(d,350))
    return [before,during,marks()]
  })
  assert.equal(result[0].length,1)
  assert.deepEqual(result[1],[...result[0],...result[0]])
  assert.deepEqual(result[2],result[0])
})
test('連點跨章三次，章節還在載入也不吞掉下一次',async t=>{
  const p=await paged(t)
  await p.evaluate(async()=>{
    window.fetch=async path=>{
      await new Promise(d=>setTimeout(d,50))
      return new Response(JSON.stringify({styles:[],bodyClass:'',inline:'',html:'<p>章'+path.split('/').pop()+'</p>'}))
    }
    await reader.start({id:'c',kind:'epub',chapters:Array.from({length:4},()=>({title:'篇',chars:2}))},[],null)
    next();next();next()
  })
  await p.waitForTimeout(1400)
  assert.equal(await p.evaluate(()=>reader.currentPos().ch),3)
})
test('橫放大字的章標題不可切半行',async t=>{
  const p=await paged(t)
  await p.setViewportSize({width:734,height:250})
  const inside=await p.evaluate(async()=>{
    window.fetch=async()=>new Response(JSON.stringify({html:'<h1>河岸散步 29</h1>'+'<p>清晨的河岸有鳥兒飛過。</p>'.repeat(20)}))
    await reader.start({id:'big',kind:'md',chapters:[{chars:200}]},[],null,
      {theme:'day',fontSize:44,lineHeight:1.85,topInset:0,bottomInset:0,typography:{layout:'pages'}})
    const a=document.querySelector('article'),r=document.createRange()
    r.selectNodeContents(a.querySelector('h1'))
    const edges=[...a.style.clipPath.matchAll(/ (-?[\d.]+)px/g)].map(x=>Number(x[1])+a.getBoundingClientRect().top)
    const box=r.getBoundingClientRect()
    return box.top>=edges[0]-1&&box.bottom<=edges[2]+1
  })
  assert.ok(inside)
})

for(const layout of ['scroll','pages'])test('圖很慢時字先出來，圖補上後字不動：'+layout,async t=>{
  const browser=await webkit.launch()
  t.after(()=>browser.close())
  const p=await browser.newPage({viewport:{width:390,height:650}})
  // 寬圖、比半頁高的圖、比欄寬小的圖都有。一張沒給寬高的 svg 很快就到，照舊等它
  const size=i=>[[1200,800],[600,1800],[120,90]][i%3]
  const draw=(w,h)=>`<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><rect width="${w}" height="${h}"/></svg>`
  const html='<p><img src="/api/img/quick.svg"></p>'+Array.from({length:60},(_,i)=>`<p id="p${i}">第${i}段清晨的河岸有鳥兒飛過，${'水面很亮。'.repeat(i%5+3)}</p>`+(i%3?'':`<p><img loading="lazy" src="/api/img/${i/3}.png?a=1&amp;b=2"></p>`)).join('')
  const sizes=Object.fromEntries(Array.from({length:20},(_,i)=>[`/api/img/${i}.png?a=1&b=2`,size(i)]))
  let late=0
  await p.route('http://reader.test/**',async r=>{
    const path=new URL(r.request().url()).pathname.slice(1)
    if(path.startsWith('api/md/'))return r.fulfill({json:{html,sizes}})
    if(path==='api/img/quick.svg')return r.fulfill({body:draw(80,200),contentType:'image/svg+xml'})
    if(path.startsWith('api/img/')){
      await new Promise(done=>setTimeout(done,1500))
      late++
      return r.fulfill({body:draw(...size(Number(path.match(/\d+/)[0]))),contentType:'image/svg+xml'})
    }
    const body=readFileSync(assets+path)
    await r.fulfill({body:path==='index.html'?body.toString().replace(/<meta http-equiv.*?>/,''):body,
      contentType:{html:'text/html',css:'text/css',js:'text/javascript'}[path.split('.').pop()]??'font/woff2'})
  })
  await p.goto('http://reader.test/index.html')
  const item={id:'a',kind:'md',title:'慢圖',chapters:[],settings:{}}
  const style={theme:'night',fontSize:17,lineHeight:1.85,topInset:0,bottomInset:0,typography:{font:'sans',layout}}
  const open=pos=>p.evaluate(async([item,pos,style])=>{
    const from=performance.now()
    await reader.start(item,[],pos,style)
    return performance.now()-from
  },[item,pos,style])
  // 每一段的位置都記，上面、畫面上、下面都不可以動
  const see=()=>p.evaluate(()=>({tops:[...document.querySelectorAll('article p[id]')].map(e=>Math.round(e.getBoundingClientRect().top)),pos:reader.currentPos().off}))
  await open(null)
  const off=await p.evaluate(()=>reader.sample(.5).off)
  await p.reload()
  late=0
  const took=await open({ch:0,off})
  assert.ok(took<700,'字等了 '+Math.round(took)+' 毫秒')
  assert.equal(late,0)
  const before=await see()
  assert.ok(Math.abs(before.pos-off)<40,JSON.stringify([before.pos,off]))
  await p.waitForFunction(()=>[...document.images].every(i=>i.complete&&i.naturalWidth),null,{timeout:15000})
  await p.waitForTimeout(100)
  assert.deepEqual(await see(),before)
  // 占位要拿乾淨，比例才不會被撐歪
  assert.deepEqual(await p.evaluate(()=>[...document.querySelectorAll('article img')].filter(i=>{
    const r=i.getBoundingClientRect()
    return i.hasAttribute('width')||i.hasAttribute('data-held')||Math.abs(r.width/r.height-i.naturalWidth/i.naturalHeight)>.02
  }).length),0)
})

test('只取消拖頁手勢衍生的點擊，下一次點按、多指及系統取消不受影響',async t=>{
  const p=await paged(t)
  const results=await p.evaluate(async()=>{
    const m=document.querySelector('main')
    const touch=(type,x,count=1)=>{
      const point={clientX:x,clientY:200}
      return m.dispatchEvent(Object.assign(new Event('touch'+type,{cancelable:true}),{
        touches:type==='end'||type==='cancel'?[]:Array(count).fill(point),changedTouches:[point]}))
    }
    const tap=()=>{touch('start',190);return touch('end',190)}
    touch('start',230);touch('move',190)
    await new Promise(done=>setTimeout(done,150))
    const back=touch('end',190)
    const next=tap()
    touch('start',270);touch('move',100)
    const turn=touch('end',100)
    const after=tap()
    touch('start',230);touch('move',190);touch('cancel',190)
    const cancel=tap()
    touch('start',230);touch('move',190);touch('start',190,2)
    const multi=touch('end',190)
    return [back,next,turn,after,cancel,multi,tap()]
  })
  // dispatchEvent 回傳 false 表示這次 touchend 取消了瀏覽器預設動作。
  assert.deepEqual(results,[false,true,false,true,true,true,true])
})

// ---------- 換章：停下前最後一格與停下後要一模一樣 ----------
// 章 0、1、4 好幾頁，章 2 一頁放得下，章 3 有自己的樣式檔（字距、留白都不同），章 1 有標題與圖
async function chapters(t,{wait=0,at=0,pos=null,layout='pages'}={}){
  const p=await page(t,read('reader.js'),true)
  await p.route(base+'/api/css/own*',async r=>{
    await new Promise(done=>setTimeout(done,60))
    await r.fulfill({contentType:'text/css',body:'.bk{letter-spacing:1px}.bk p, .bk li{margin:0 0 31px;text-indent:3em}@media (min-width:1px){.bk h2{font-size:40px}}'})
  })
  await p.evaluate(async([wait,at,pos,layout])=>{
    const lines=(n,count)=>Array.from({length:count},(_,i)=>`<p>章${n}第${i}段，${'清晨的河岸有鳥兒飛過，船慢慢靠岸。'.repeat(i%3+1)}</p>`).join('')
    const picture='data:image/svg+xml,'+encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="200" height="130"><rect width="200" height="130" fill="teal"/></svg>')
    const html=[lines(0,31),'<h2>第二章的標題</h2>'+lines(1,12)+`<img src="${picture}">`+lines(1,21),lines(2,2),'<h2>有樣式的章</h2>'+lines(3,27),lines(4,40)]
    window.wait=wait
    window.fetch=async path=>{
      const n=Number(path.split('/').pop())
      await new Promise(done=>setTimeout(done,window.wait))
      return new Response(JSON.stringify({styles:n===3?['/api/css/own']:[],bodyClass:'',inline:n===3?'.bk{color:rgb(0,0,200)}':'',html:html[n]}))
    }
    window.sent=[]
    window.webkit={messageHandlers:{reader:{postMessage:m=>sent.push(m)}}}
    window.look={theme:'day',fontSize:17,lineHeight:1.85,topInset:20,bottomInset:30,typography:{layout}}
    await reader.start({id:'jump',kind:'epub',chapters:html.map((_,i)=>({title:'章名'+i,chars:900}))},[],{ch:at,...pos},look)
    const m=document.querySelector('main')
    window.drag=(type,x)=>m.dispatchEvent(Object.assign(new Event('touch'+type,{cancelable:true}),{
      touches:[{clientX:x,clientY:210}],changedTouches:[{clientX:x,clientY:210}]}))
    window.tapAt=x=>m.dispatchEvent(new MouseEvent('click',{clientX:x,clientY:250,bubbles:true}))
    // 畫面正中央最上面那張卡看得到的每一行：字與上緣（裁掉的不算）
    window.lines=()=>{
      const card=document.elementsFromPoint(195,320).find(e=>e.closest('.card'))?.closest('.card')
      if(!card)return ['沒有內文卡']
      const box=card.getBoundingClientRect(),bk=card.querySelector('.bk'),y=bk.getBoundingClientRect().top
      const edge=[...bk.style.clipPath.matchAll(/ (-?[\d.]+)px/g)].map(x=>Number(x[1])+y)
      const top=Math.max(box.top,edge[0]??-1e9),bottom=Math.min(box.bottom,edge[2]??1e9)
      const out=[],walker=document.createTreeWalker(bk,NodeFilter.SHOW_TEXT),r=document.createRange()
      for(let n;n=walker.nextNode();){
        r.selectNodeContents(n)
        for(const c of r.getClientRects())if(c.bottom>top&&c.top<bottom)out.push(n.data.slice(0,9)+' '+Math.round(c.left)+','+c.top.toFixed(1))
      }
      return out
    }
    // 停在動畫最後一格
    window.freeze=()=>{window.held=document.getAnimations();for(const a of held){a.pause();a.currentTime=a.effect.getTiming().duration}}
    window.release=()=>{for(const a of held)a.finish()}
  },[wait,at,pos,layout])
  await p.waitForTimeout(450)
  return p
}
const frame=async p=>({lines:await p.evaluate(()=>lines()),shot:(await p.screenshot()).toString('base64')})
// act 做完就把動畫停在最後一格，拍一張；放它停下，再拍一張
async function compare(p,act,name){
  await p.evaluate(act)
  await p.evaluate(()=>freeze())
  await p.waitForTimeout(150)
  assert.ok(await p.evaluate(()=>held.length),name+'：沒有滑動')
  const last=await frame(p)
  await p.evaluate(()=>release())
  await p.waitForTimeout(60)
  const soon=await frame(p)
  await p.waitForTimeout(500)
  const after=await frame(p)
  assert.deepEqual(last.lines,after.lines,name+'：行與位置')
  assert.deepEqual(soon.lines,after.lines,name+'：剛停下時')
  assert.ok(last.shot===after.shot&&soon.shot===after.shot,name+'：像素')
  return after
}
const chapter=p=>p.evaluate(()=>reader.currentPos().ch)

for(const [name,at,pos,x,to] of [
  ['往後',0,{frac:1},360,1],['往回',1,null,30,0],['往後到一頁的短章',1,{frac:1},360,2],['往回到一頁的短章',3,null,30,2],
  ['往後到有樣式的章',2,null,360,3],['往回到有樣式的章',4,null,30,3],
])test('換章不跳，'+name,async t=>{
  const p=await chapters(t,{at,pos})
  await compare(p,`tapAt(${x})`,name)
  assert.equal(await chapter(p),to)
  if(to<at)assert.ok(await p.evaluate(()=>{const m=document.querySelector('main');return m.scrollTop>=m.scrollHeight-m.clientHeight-2}))
})
test('換章不跳，慢拖與快甩',async t=>{
  const p=await chapters(t,{at:1})
  for(const [d,to] of [[1,0],[-1,1],[1,0]]){
    await p.evaluate(d=>{drag('start',200-d*60);drag('move',200);drag('move',200+d*90)},d)
    await p.waitForTimeout(250)
    await compare(p,`drag('end',${200+d*90})`,'慢拖 '+d)
    assert.equal(await chapter(p),to)
  }
  await compare(p,"drag('start',210);drag('move',190);drag('end',180)",'快甩')
  assert.equal(await chapter(p),1)
})
test('單欄按上一章、下一章也用滑的，停下前後相同，都到章首',async t=>{
  const p=await chapters(t,{at:1,pos:{frac:.5}})
  for(const to of [2,3,2,1,0]){
    await p.evaluate(to=>{window.going=reader.jump(to,null,null)},to)
    await p.waitForFunction(()=>document.getAnimations().length,null,{timeout:1500})
    await compare(p,'0','按到章 '+to)
    assert.deepEqual(await p.evaluate(async()=>{await going;return [reader.currentPos().ch,document.querySelector('main').scrollTop]}),[to,0])
  }
})
// 每一格記下畫面正中央看到什麼
const watch=p=>p.evaluate(()=>{
  window.seen=[]
  // 取樣點剛好落在兩頁中間的細縫時不算
  const seam=()=>[...document.querySelectorAll('.card')].some(c=>{const r=c.getBoundingClientRect();return Math.min(Math.abs(r.left-195),Math.abs(r.right-195))<1})
  // 滑動中兩張卡要一直緊貼。每問一次位置，WebKit 都照當下的時鐘重算；兩次問話之間跳 1 毫秒就差好幾點。
  // 所以原頁前後各量一次，兩次相同才是同一刻，這一格才算數；一直量不到同一刻就當作沒過
  window.gap=0
  const left=c=>c.getBoundingClientRect().left
  window.apart=()=>{
    const [m,n]=[document.querySelector('main'),document.querySelector('.next')]
    for(let i=0;n&&i<50;i++){const x=left(m),y=left(n);if(left(m)===x)return Math.abs(Math.abs(x-y)-390)}
    return Infinity
  }
  const look=()=>{const l=lines().join('|');if(seen.at(-1)!==l&&!seam())seen.push(l);if(document.getAnimations().length)gap=Math.max(gap,apart());window.looking=requestAnimationFrame(look)}
  look()
})
test('量縫的尺：兩次問話隔再久也不會誤報，動畫真的錯開 2 毫秒就抓得到',async t=>{
  const p=await chapters(t,{at:1})
  await p.waitForTimeout(400)
  await watch(p)
  const [old,fresh,real]=await p.evaluate(async()=>{
    const main=document.querySelector('main'),left=c=>c.getBoundingClientRect().left,frame=()=>new Promise(requestAnimationFrame)
    let old=0,fresh=0,real=0
    tapAt(360);await frame();await frame()
    const next=document.querySelector('.next'),[a,c]=[main,next].map(e=>e.getAnimations()[0])
    await Promise.all([a.ready,c.ready])
    for(let i=0;i<4;i++){
      const x=left(main);for(const t=performance.now();performance.now()-t<4;);
      old=Math.max(old,Math.abs(Math.abs(x-left(next))-390))
      fresh=Math.max(fresh,apart())
      await frame()
    }
    c.startTime+=2
    real=apart()
    return [old,fresh,real]
  })
  assert.ok(old>1,'故意隔 4 毫秒量，要重現舊尺的誤報：'+old)
  assert.ok(fresh<1,'同一刻量是緊貼的：'+fresh)
  assert.ok(real>1,'真的錯開要抓得到：'+real)
})
for(const [name,reduce] of [['滑動',false],['減少動態效果',true]])test('下一章來得慢，只會看到原頁、章名頁、正確的頁：'+name,async t=>{
  const p=await chapters(t,{at:1,wait:350})
  if(reduce)await p.emulateMedia({reducedMotion:'reduce'})
  // 讓預備好的作廢，從頭載
  await p.evaluate(()=>{reader.apply({...look,fontSize:18})})
  await p.waitForTimeout(40)
  const before=(await frame(p)).lines.join('|')
  await watch(p)
  await p.evaluate(()=>tapAt(30))
  await p.waitForTimeout(1500)
  const after=(await frame(p)).lines.join('|')
  assert.equal(await chapter(p),0)
  // 滑動中同一行的左右位置會變，只比字與高度
  const plain=s=>s.replace(/ -?\d+,/g,' ')
  const extra=[...new Set((await p.evaluate(()=>seen)).map(plain))].filter(s=>s!==plain(before)&&s!==plain(after)&&!/^章名0 [\d.]+$/.test(s))
  assert.deepEqual(extra,[])
  assert.ok(await p.evaluate(()=>gap)<1)
  assert.equal(await p.locator('.card').first().evaluate(m=>m.tagName),'MAIN')
})
test('捲動讀法換章：等定位好才換上去，不露出白頁與錯的位置',async t=>{
  const p=await chapters(t,{at:0,layout:'scroll',wait:80})
  await p.route(base+'/api/img/slow',async r=>{
    await new Promise(done=>setTimeout(done,300))
    await r.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="300" height="500"/>'})
  })
  await p.evaluate(()=>{
    const old=window.fetch
    window.fetch=async path=>{
      const d=await (await old(path)).json()
      d.html='<img src="/api/img/slow">'+d.html
      return new Response(JSON.stringify(d))
    }
  })
  const before=(await frame(p)).lines.join('|')
  await watch(p)
  await p.evaluate(()=>reader.jump(4,{off:600}))
  await p.waitForTimeout(400)
  const after=(await frame(p)).lines.join('|')
  assert.deepEqual((await p.evaluate(()=>seen)).filter(s=>s!==before&&s!==after),[])
  assert.notEqual(before,after)
})
test('章節專屬樣式只管自己那一章，滑動中與換章後都不外漏',async t=>{
  const p=await chapters(t,{at:2})
  const color=()=>p.evaluate(()=>[...document.querySelectorAll('.bk')].filter(b=>b.textContent.startsWith('章2')).map(b=>getComputedStyle(b.querySelector('p')).textIndent+getComputedStyle(b).color))
  const plain=await color()
  await p.evaluate(()=>{drag('start',300);drag('move',120)})
  await p.waitForTimeout(200)
  assert.deepEqual([...new Set(await color())],[...new Set(plain)])
  assert.ok(!plain[0].startsWith('51px'))
  await p.evaluate(()=>drag('end',120))
  await p.waitForTimeout(500)
  const styled=()=>p.evaluate(()=>{const b=document.querySelector('main .bk');return [getComputedStyle(b.querySelector('p')).textIndent,getComputedStyle(b).color,getComputedStyle(b.querySelector('h2')||b).fontSize]})
  assert.deepEqual(await styled(),['51px','rgb(0, 0, 200)','40px'])
  await p.evaluate(()=>tapAt(30))
  await p.waitForTimeout(600)
  assert.deepEqual([...new Set(await color())],[...new Set(plain)])
})
test('進度只在翻過去才記：彈回不記，跨章記一次',async t=>{
  const p=await chapters(t,{at:1})
  const saved=()=>p.evaluate(()=>sent.filter(m=>m.user).map(m=>m.position.ch))
  await p.evaluate(()=>{sent.length=0;drag('start',200);drag('move',240)})
  await p.waitForTimeout(200)
  await p.evaluate(()=>drag('end',240))
  await p.waitForTimeout(500)
  assert.deepEqual(await saved(),[])
  assert.equal(await chapter(p),1)
  await p.evaluate(()=>tapAt(30))
  await p.waitForTimeout(700)
  assert.deepEqual(await saved(),[0])
})
test('下一章的畫線在滑進來時就在',async t=>{
  const p=await chapters(t,{at:0,pos:{frac:1}})
  await p.evaluate(()=>reader.setMarks([{id:'a',item:'jump',ch:1,start:10,end:30,quote:'',note:'x',color:'',updated:1}]))
  await compare(p,'tapAt(360)','有畫線')
  assert.equal(await p.evaluate(()=>CSS.highlights.get('mark').size),1)
})
test('下一章抓不到：留在原頁並說明，不留章名頁',async t=>{
  const p=await chapters(t,{at:1})
  const before=await frame(p)
  await p.evaluate(()=>{window.fetch=async()=>new Response('{}',{status:503});reader.apply({...look,fontSize:18});reader.apply(look)})
  await p.waitForTimeout(400)
  await p.evaluate(()=>tapAt(30))
  await p.waitForTimeout(700)
  assert.deepEqual((await frame(p)).lines,before.lines)
  assert.equal(await p.locator('#note').isVisible(),true)
  assert.equal(await chapter(p),1)
})
// 兩列都開、收底部、全螢幕，開關後隔多久跨章都一樣
const bars={both:[20,90],nobottom:[20,30],full:[0,26]}
for(const [name,at,pos,x,to] of [['往後',0,{frac:1},360,1],['往回',1,null,30,0],['往後到有樣式的章',2,null,360,3]])
for(const gap of [0,1,60,700])test(`開關工具列後 ${gap} 毫秒跨章不跳，${name}`,async t=>{
  for(const [from,then] of [['both','full'],['full','both'],['nobottom','full']]){
    const p=await chapters(t,{at,pos})
    const set=([topInset,bottomInset])=>p.evaluate(v=>reader.apply({...look,...v}),{topInset,bottomInset})
    await set(bars[from])
    await p.waitForTimeout(700)
    if(pos)await p.evaluate(()=>reader.jump(0,{frac:1}))
    await p.waitForTimeout(400)
    await p.evaluate(([topInset,bottomInset])=>{window.next={...look,topInset,bottomInset}},bars[then])
    // 變矮的話，章尾多出來的行要先翻完，不能直接跳到下一章
    if(then==='both'&&pos){await set(bars[then]);await p.waitForTimeout(200);await p.evaluate(()=>reader.jump(0,{frac:1}));await set(bars[from]);await set(bars[then]);await p.waitForTimeout(gap);await p.evaluate(()=>reader.jump(0,{frac:1}));await compare(p,`tapAt(${x})`,from+'→'+then)}
    else if(gap){await p.evaluate(()=>reader.apply(next));await p.waitForTimeout(gap);await compare(p,`tapAt(${x})`,from+'→'+then)}
    else await compare(p,`reader.apply(next);tapAt(${x})`,from+'→'+then)
    assert.equal(await chapter(p),to)
    await p.close()
  }
})
test('開關工具列後馬上翻頁再翻一頁，不會被拉回前一頁',async t=>{
  const p=await chapters(t,{at:1}),at=()=>p.evaluate(()=>document.querySelector('main').scrollTop)
  await p.evaluate(()=>{reader.apply({...look,topInset:0,bottomInset:26});tapAt(360)})
  await p.waitForTimeout(600)
  const one=await at()
  assert.ok(one>100)
  await p.evaluate(()=>tapAt(360))
  await p.waitForTimeout(600)
  assert.ok(await at()>one+100)
})
test('隔壁章提早抓不到：不出聲，真的翻過去才說',async t=>{
  const p=await chapters(t,{at:1})
  await p.evaluate(()=>{window.asked=0;window.fetch=async()=>{asked++;return new Response('{}',{status:503})};reader.apply({...look,fontSize:18});reader.apply(look);sent.length=0})
  await p.waitForTimeout(900)
  assert.ok(await p.evaluate(()=>asked)>0,'要真的提早抓過')
  assert.equal(await p.locator('#note').isVisible(),false)
  assert.deepEqual(await p.evaluate(()=>sent.filter(m=>m.missed!=null)),[])
  await p.evaluate(()=>tapAt(30))
  await p.waitForTimeout(700)
  assert.equal(await p.locator('#note').isVisible(),true)
  assert.deepEqual(await p.evaluate(()=>sent.filter(m=>m.missed!=null)),[{missed:0}])
})
test('換章不跳：三種字體、放大字、簡轉繁',async t=>{
  const p=await chapters(t,{at:0,pos:{frac:1}})
  for(const [font,fontSize] of [['serif',17],['kai',22],['sans',30]]){
    await p.evaluate(async([font,fontSize])=>{reader.apply({...look,fontSize,typography:{layout:'pages',font}});await reader.jump(0,{frac:1})},[font,fontSize])
    await p.waitForTimeout(500)
    await compare(p,'tapAt(360)',font+' 往後')
    await p.waitForTimeout(300)
    await compare(p,'tapAt(30)',font+' 往回')
  }
  await p.evaluate(async()=>{await reader.convert(true);await reader.jump(0,{frac:1})})
  await p.waitForTimeout(500)
  await compare(p,'tapAt(360)','轉換後往後')
  assert.equal(await chapter(p),1)
})
for(const gap of [0,60,140,300])test('連翻跨好幾章，每一格都是原頁、章名頁或該章正確的頁，間隔 '+gap,async t=>{
  const p=await chapters(t,{at:0,pos:{frac:1}})
  await p.evaluate(()=>{window.fetch=async path=>{
    const n=Number(path.split('/').pop())
    await new Promise(done=>setTimeout(done,30))
    return new Response(JSON.stringify({styles:n%2?['/api/css/own']:[],bodyClass:'',inline:'',html:'<p>短章'+n+'，清晨的河岸。</p>'}))
  };return reader.start({id:'short',kind:'epub',chapters:Array.from({length:6},(_,i)=>({title:'章名'+i,chars:9}))},[],null,look)})
  await p.waitForTimeout(400)
  const right=[]
  for(let n=0;n<5;n++){
    await p.evaluate(n=>reader.jump(n,{frac:0}),n)
    right.push(await p.evaluate(()=>lines().join('|').replace(/ -?\d+,/g,' ')))
  }
  await p.evaluate(()=>reader.jump(0,{frac:0}))
  await p.waitForTimeout(400)
  await watch(p)
  for(const x of [360,30]){
    for(let i=0;i<4;i++){await p.evaluate(x=>tapAt(x),x);await p.waitForTimeout(gap)}
    await p.waitForTimeout(1500)
    assert.equal(await chapter(p),x>200?4:0)
  }
  assert.ok(await p.evaluate(()=>gap)<1)
  const seen=[...new Set((await p.evaluate(()=>seen)).map(s=>s.replace(/ -?\d+,/g,' ')))]
  assert.deepEqual(seen.filter(s=>!right.includes(s)&&!/^章名\d [\d.]+$/.test(s)),[])
})
test('下一章是直排：先滑章名頁，換好才看到內文',async t=>{
  const p=await chapters(t,{at:0})
  await p.evaluate(()=>{window.fetch=async path=>{
    const n=Number(path.split('/').pop())
    return new Response(JSON.stringify({styles:[],bodyClass:'',inline:n?'.bk{writing-mode:vertical-rl}':'',html:('<p>第'+n+'章，清晨的河岸有鳥兒飛過。</p>').repeat(n?30:2)}))
  };return reader.start({id:'v',kind:'epub',chapters:[{title:'章名0',chars:9},{title:'章名1',chars:9}]},[],null,look)})
  await p.waitForTimeout(400)
  await p.evaluate(()=>{window.cards=new Set();const see=()=>{const c=document.elementsFromPoint(195,320)[0]?.closest('.card')??document.elementsFromPoint(195,40).find(e=>e.closest('.card'))?.closest('.card');if(c)cards.add(c.textContent.slice(0,3)+document.body.dataset.flow);requestAnimationFrame(see)};see();tapAt(360)})
  await p.waitForTimeout(900)
  assert.deepEqual(await p.evaluate(()=>[...cards]),['第0章page','章名1page','第1章vrl'])
  assert.equal(await p.locator('.card').count(),1)
  await p.evaluate(()=>tapAt(360))  // 直排往回
  await p.waitForTimeout(700)
  assert.equal(await chapter(p),0)
  assert.equal(await p.locator('body').getAttribute('data-flow'),'page')
})
test('樣式檔載不到，章照樣開得起來',async t=>{
  const p=await chapters(t,{at:2})
  await p.route(base+'/api/css/own*',r=>r.abort())
  await p.evaluate(()=>{reader.apply({...look,fontSize:18});window.error='';return reader.jump(3,null).catch(e=>{window.error=String(e)})})
  assert.equal(await p.evaluate(()=>window.error),'')
  assert.equal(await chapter(p),3)
})
// 圖晚到、到了大小不同、或根本沒有：翻完直接量正式那張卡，沒有一行被切半，下一頁從被切的那行開始
for(const kind of ['lost','pair','unknown','wide','tall'])test('圖晚到時單欄翻頁不切行：'+kind,async t=>{
  const p=await slowBook(t,assets,{kinds:[kind],wait:700})
  const set=v=>p.evaluate(v=>{look={...look,...v};reader.apply(look)},v)
  const ok=async name=>assert.equal(await cuts(p),'',name)
  await set({typography:{font:'sans',layout:'scroll'}})
  await set({topInset:0,bottomInset:26})
  await p.waitForTimeout(200)
  await set({topInset:60,bottomInset:58})
  await set({typography:{font:'sans',layout:'pages'}})
  for(const [x,n] of [[360,7],[30,4]])for(let i=1;i<=n;i++){
    await p.evaluate(x=>tapAt(x),x)
    await p.waitForTimeout(330)
    await ok((x>200?'往後':'往前')+i)
  }
  await p.waitForTimeout(1200)
  await ok('圖都到了')
  // 圖到齊後，下一頁的起點要跟正式卡當場算的一樣
  for(let i=0;i<3;i++){
    const next=await p.evaluate(()=>measure().next)
    await p.evaluate(()=>tapAt(360))
    await p.waitForTimeout(330)
    assert.ok(Math.abs(await p.evaluate(()=>measure().scroll)-next)<2)
    await ok('到齊後往後'+i)
  }
})
// 圖在翻頁途中到：下一頁要接著上一頁的最後一行，不漏也不重複
for(const kinds of [['lost'],['pair'],['unknown'],['lost','wide','pair','unknown','tall']])test('翻頁途中圖到了不漏字不重複：'+kinds.join('、'),async t=>{
  for(const wait of [700,1100,1500]){
    const p=await slowBook(t,assets,{wait,kinds})
    for(let i=1;i<=7;i++){
      const a=await linesThenTap(p,360)
      await p.waitForTimeout(260)
      await stopped(p)
      const b=await lines(p)
      if(a.last!=null&&b.first!=null)assert.equal(b.first-a.last,1,`圖等 ${wait}，第 ${i} 次翻頁`)
    }
  }
})
// 圖讓內文變高、還沒輪到重排，記位置的計時器先響：不可以把擠上來的那行記成讀到的位置
test('記位置時內文剛變高，翻頁不重複',async t=>{
  const p=await slowBook(t,assets,{wait:60000,kinds:['unknown']})
  await p.evaluate(()=>{
    const real=window.setTimeout
    window.setTimeout=(f,ms,...rest)=>real(ms===150?()=>{
      if(window.grow){
        window.grow=false
        for(const i of [...document.querySelectorAll('main img')].slice(0,4))Object.assign(i.style,{width:'120px',height:'90px'})
        window.grew=true
      }
      f()
    }:f,ms,...rest)
  })
  for(let i=0;i<3;i++){await p.evaluate(()=>tapAt(360));await p.waitForTimeout(700)}
  await p.evaluate(()=>{window.grow=true})
  const a=await linesThenTap(p,360)
  await p.waitForTimeout(900)
  assert.ok(await p.evaluate(()=>window.grew))
  assert.equal((await lines(p)).first-a.last,1)
})
// 內文剛變高或變矮、還沒重排，這一瞬間就翻頁：要從眼前看到的那一頁算起
for(const height of ['90px','0px'])test('內文剛變成另一種高度就翻頁，不漏不重複：'+height,async t=>{
  const p=await slowBook(t,assets,{wait:60000,kinds:['unknown']})
  if(height==='0px')await p.evaluate(()=>{for(const i of [...document.querySelectorAll('main img')].slice(0,4))Object.assign(i.style,{width:'120px',height:'90px'})})
  for(let i=0;i<4;i++){await p.evaluate(()=>tapAt(360));await p.waitForTimeout(700)}
  const a=await p.evaluate(height=>{
    const now=linesNow()
    for(const i of [...document.querySelectorAll('main img')].slice(0,4))Object.assign(i.style,{width:'120px',height})
    tapAt(360)
    return {now,out:linesNow()}  // out：重排後正要滑出去的那一頁
  },height)
  await p.waitForTimeout(900)
  assert.equal(a.out.first,a.now.first)
  // 重排後第一行貼齊頂端，底下可能多擠進一行。那一行在滑出去的頁上看得到
  assert.ok(a.out.last-a.now.last<=1&&a.out.last>=a.now.last,`重排前到 ${a.now.last}，重排後到 ${a.out.last}`)
  assert.equal((await lines(p)).first-a.out.last,1)
})
// 這一頁最上面的東西：第幾行字，或哪張圖。有些頁的第一行是上一段的尾巴，只有幾個字，中間是空的
const heads=[['直放',390,700,17],['橫放大字',750,390,44]]
for(const [name,width,height,fontSize] of heads)for(const kinds of [['lost'],['wide','small']])test(`開關下面那排，每一頁的最上面都不換：${name}，${kinds}`,async t=>{
  const p=await slowBook(t,assets,{wait:0,kinds,count:90})
  await p.setViewportSize({width,height})
  const set=bottomInset=>p.evaluate(v=>reader.apply({...look,...v}),{bottomInset,fontSize})
  const head=async()=>{
    await p.waitForTimeout(250)
    return p.evaluate(()=>{
      const {shown:[top,bottom]}=measure(),line=linesNow().first
      const image=[...document.querySelectorAll('main img')].find(i=>{const r=i.getBoundingClientRect();return r.height&&r.top>=top-1.5&&r.top<bottom})
      const walker=document.createTreeWalker(document.querySelector('main .bk'),NodeFilter.SHOW_TEXT),range=document.createRange()
      let text=Infinity
      for(let n;n=walker.nextNode();)if(n.data.trim()){range.selectNodeContents(n);for(const c of range.getClientRects())if(c.top>=top-1.5)text=Math.min(text,c.top)}
      return image&&image.getBoundingClientRect().top<text?image.getAttribute('src'):line
    })
  }
  await set(58)
  await p.waitForTimeout(500)
  const bad=[]
  let pages=0
  for(;pages<25;pages++){
    await p.evaluate(()=>tapAt(innerWidth*.9))
    await p.waitForTimeout(500)
    if(await p.evaluate(()=>{const m=document.querySelector('main');return m.scrollTop>m.scrollHeight-m.clientHeight*2.5}))break
    const at=await head()
    await set(26)
    const open=await head()
    await set(58)
    const back=await head()
    if(open!==at||back!==at)bad.push(`第 ${pages} 頁 ${at} → ${open} → ${back}`)
  }
  assert.ok(pages>=8,'只翻了 '+pages+' 頁')
  assert.deepEqual(bad,[])
})
// 記下的位置就是這一頁的第一行：關掉重開、切換簡轉繁，都不可以少掉上一段的尾巴
for(const [name,width,height,fontSize] of heads)test('第一行是上一段的尾巴，關掉重開與切換簡轉繁都還在：'+name,async t=>{
  const p=await slowBook(t,assets,{wait:0,kinds:['lost'],count:90})
  await p.setViewportSize({width,height})
  await p.evaluate(fontSize=>{look.fontSize=fontSize;reader.apply(look)},fontSize)
  await p.waitForTimeout(500)
  const bad=[]
  let tails=0
  for(let i=0;i<25;i++){
    await p.evaluate(()=>tapAt(innerWidth*.9))
    await p.waitForTimeout(500)
    const [at,tail,pos]=await p.evaluate(()=>{
      const at=linesNow().first,top=measure().shown[0],range=document.createRange()
      const tail=[...document.querySelectorAll('main p')].some(e=>{range.selectNodeContents(e);const r=[...range.getClientRects()].filter(r=>r.height);return r.length>1&&Math.abs(r.at(-1).top-top)<30&&r.at(-1).width<innerWidth*.4})
      return [at,tail,reader.currentPos()]
    })
    if(!tail)continue
    tails++
    await p.evaluate(()=>reader.convert(false))
    await p.waitForTimeout(250)
    const same=(await lines(p)).first
    await p.evaluate(pos=>reader.start({id:'a',kind:'md',title:'慢圖',chapters:[],settings:{}},[],pos,look),pos)
    await p.waitForTimeout(250)
    const again=(await lines(p)).first
    if(same!==at||again!==at)bad.push(`第 ${i} 頁 ${at} → ${same} → ${again}`)
  }
  assert.ok(tails>=2,'只遇到 '+tails+' 次')
  assert.deepEqual(bad,[])
})
test('捲動改成翻頁、換字級之後再開關下面那排：不切行，也不回到舊的位置',async t=>{
  const p=await slowBook(t,assets,{wait:0,kinds:['lost'],count:90})
  const set=(v,typography={})=>p.evaluate(([v,typography])=>{Object.assign(look,v);look.typography={...look.typography,...typography};reader.apply(look)},[v,typography])
  const paragraph=()=>p.evaluate(()=>[...document.querySelectorAll('main p[id]')].findIndex(e=>e.getBoundingClientRect().bottom>measure().shown[0]+5))
  await set({},{layout:'scroll'})
  for(const y of [3011,4507,6203]){
    await set({},{layout:'scroll'})
    await p.evaluate(y=>{document.querySelector('main').scrollTop=y},y)
    await p.waitForTimeout(400)
    const off=await p.evaluate(()=>reader.currentPos().off)
    await set({},{layout:'pages'})
    await p.waitForTimeout(400)
    const near=await p.evaluate(()=>reader.currentPos().off)
    assert.ok(Math.abs(near-off)<40,`捲動 ${off}，翻頁 ${near}`)
    for(const change of [{bottomInset:26},{fontSize:24},{bottomInset:58},{fontSize:17},{bottomInset:26},{bottomInset:58}]){
      const at=await paragraph()
      await set(change)
      await p.waitForTimeout(400)
      assert.equal(await cuts(p),'',JSON.stringify(change))
      assert.ok(Math.abs(await paragraph()-at)<=1,JSON.stringify([y,change,at,await paragraph()]))
    }
  }
})
// 上下捲動也一樣：上緣那一行只有幾個字（段尾、小標題）時，關掉重開、切換簡轉繁都要回到那一行
for(const how of ['關掉重開','切換簡轉繁'])for(const [name,width,height,fontSize] of heads)test(`上下捲動，上緣是短的一行，${how}還在那一行：${name}`,async t=>{
  const p=await page(t,read('reader.js'))
  await p.setViewportSize({width,height})
  await p.evaluate(async fontSize=>{
    const html=Array.from({length:60},(_,i)=>(i%4?'':`<h2>第${i}節</h2>`)+`<p>第${i}段清晨的河岸有鳥兒飛過，${'水面很亮，船慢慢靠岸。'.repeat(i%5+1)}</p>`).join('')
    window.fetch=async()=>new Response(JSON.stringify({html}))
    window.look={theme:'day',fontSize,lineHeight:1.85,topInset:60,bottomInset:58,typography:{font:'sans',layout:'scroll'}}
    window.begin=pos=>reader.start({id:'a',kind:'md',title:'短行',chapters:[],settings:{}},[],pos,look)
    // 每一行的上下緣與右緣，離卡片上緣多遠
    window.rows=()=>{
      const main=document.querySelector('main'),box=main.getBoundingClientRect(),range=document.createRange(),out=[]
      const walker=document.createTreeWalker(main.querySelector('.bk'),NodeFilter.SHOW_TEXT)
      for(let n;n=walker.nextNode();){
        if(!n.data.trim())continue
        range.selectNodeContents(n)
        for(const r of range.getClientRects())out.push({top:r.top-box.top,bottom:r.bottom-box.top,short:r.right<box.left+box.width/2})
      }
      return out
    }
    await begin(null)
  },fontSize)
  const bad=[],seen={short:0,long:0}
  for(let y=200;y<3000;y+=37){
    const at=await p.evaluate(async y=>{
      const main=document.querySelector('main')
      main.scrollTop=y
      await new Promise(done=>setTimeout(done,200))
      const all=rows(),line=all.findIndex(r=>r.top<=24&&r.bottom>24)
      return {line,short:all[line]?.short,pos:reader.currentPos(),end:main.scrollTop>main.scrollHeight-main.clientHeight-200}
    },y)
    if(at.end)break
    if(at.line<0)continue  // 剛好壓在兩行中間的空白
    seen[at.short?'short':'long']++
    const top=await p.evaluate(async([line,pos,how])=>{
      if(how==='關掉重開')await begin(pos)
      else await reader.convert(false)
      await new Promise(done=>setTimeout(done,60))
      return rows()[line].top
    },[at.line,at.pos,how])
    if(Math.abs(top-20)>2)bad.push(`捲到 ${y}，第 ${at.line} 行（${at.short?'短':'長'}）跑到 ${top.toFixed(0)}`)
  }
  assert.ok(seen.short>=5&&seen.long>=5,JSON.stringify(seen))
  assert.deepEqual(bad,[],JSON.stringify(seen))
})
// 中英對照只顯示一種：另一種藏起來，量不到大小。上緣是短的一行時，記的字不可以落在藏起來的那種，關掉重開要回到那一行
for(const bi of ['zh','en'])for(const [name,width,height,fontSize] of heads)test(`中英對照只顯示${bi==='zh'?'中文':'英文'}，上下捲動上緣是短的一行，關掉重開還在那一行：${name}`,async t=>{
  const p=await page(t,read('reader.js'))
  await p.setViewportSize({width,height})
  await p.evaluate(async([fontSize,bi])=>{
    const html=Array.from({length:60},(_,i)=>(i%4?'':`<h2>第${i}節</h2>`)+
      `<p class="src">Paragraph ${i}. Birds fly over the river at dawn. ${'The water shines and the boat comes in. '.repeat(i%5+1)}</p>`+
      `<p class="tgt">第${i}段清晨的河岸有鳥兒飛過，${'水面很亮，船慢慢靠岸。'.repeat(i%5+1)}</p>`).join('')
    window.fetch=async()=>new Response(JSON.stringify({html}))
    window.look={theme:'day',fontSize,lineHeight:1.85,topInset:60,bottomInset:58,typography:{font:'sans',layout:'scroll',bilingual:bi}}
    window.begin=pos=>reader.start({id:'a',kind:'md',title:'對照',lang:'bi',bilingual:true,chapters:[],settings:{}},[],pos,look)
    // 看得到的每一行，離卡片上緣多遠。藏起來的那種語言量不到，不算
    window.rows=()=>{
      const main=document.querySelector('main'),box=main.getBoundingClientRect(),range=document.createRange(),out=[]
      const walker=document.createTreeWalker(main.querySelector('.bk'),NodeFilter.SHOW_TEXT)
      for(let n;n=walker.nextNode();){
        if(!n.data.trim())continue
        range.selectNodeContents(n)
        for(const r of range.getClientRects())if(r.height)out.push({top:r.top-box.top,bottom:r.bottom-box.top,short:r.right<box.left+box.width/2,text:n.data.slice(0,12)})
      }
      return out
    }
    await begin(null)
  },[fontSize,bi])
  // 真的藏起來了，不然這個測試量不到毛病
  assert.ok(await p.evaluate(bi=>[...document.querySelectorAll(bi==='zh'?'.bk .src':'.bk .tgt')].every(e=>!e.getClientRects().length),bi))
  const bad=[],seen={short:0,long:0}
  for(let y=200;y<6000;y+=37){
    const at=await p.evaluate(async y=>{
      const main=document.querySelector('main')
      main.scrollTop=y
      await new Promise(done=>setTimeout(done,200))
      const all=rows(),line=all.findIndex(r=>r.top<=24&&r.bottom>24)
      return {line,short:all[line]?.short,text:all[line]?.text,pos:reader.currentPos(),end:main.scrollTop>main.scrollHeight-main.clientHeight-200}
    },y)
    if(at.end)break
    if(at.line<0)continue  // 剛好壓在兩行中間的空白
    seen[at.short?'short':'long']++
    const top=await p.evaluate(async([line,pos])=>{
      await begin(pos)
      await new Promise(done=>setTimeout(done,60))
      return rows()[line]?.top??NaN
    },[at.line,at.pos])
    if(!(Math.abs(top-20)<=2))bad.push(`捲到 ${y}，第 ${at.line} 行（${at.short?'短':'長'}，${at.text}）存第 ${at.pos.off} 字，重開跑到 ${top.toFixed(0)}`)
  }
  assert.ok(seen.short>=5&&seen.long>=5,JSON.stringify(seen))
  assert.deepEqual(bad,[],JSON.stringify(seen))
})
// 有聲書：沒在播的時候，讀到哪、聲音就記到哪，下次從那一句唸。上緣那一行只有段尾幾個字時，不可以跳過那一句
for(const layout of ['scroll','pages'])for(const [name,width,height,fontSize] of heads)test(`有聲書記下的那一句就在最上面那一行：${layout==='pages'?'單欄翻頁':'上下捲動'}，${name}`,async t=>{
  const p=await page(t,read('reader.js'))
  await p.setViewportSize({width,height})
  await p.evaluate(async([layout,fontSize])=>{
    const words=[],html=Array.from({length:120},(_,i)=>{
      const lines=Array.from({length:i%3+1},(_,j)=>`第${i}段第${j}句，${'河岸的鳥兒飛過水面，'.repeat((i*7+j*3)%5%3)}天亮了。`)
      words.push(...lines)
      return (i%4?'':`<h2>第${i}節</h2>`)+`<p>${lines.join('')}</p>`  // 小標題不唸
    }).join('')
    const at=n=>new Date(n*2000).toISOString().slice(11,23)
    const vtt='WEBVTT\n\n'+words.map((w,n)=>`${at(n)} --> ${at(n+1)}\n${w}\n`).join('\n')
    window.fetch=async path=>new Response(String(path).includes('vtt')?vtt:JSON.stringify({html}))
    await reader.start({id:'a',kind:'md',title:'有聲',chapters:[],settings:{},audio:{id:'s',vtt:'/a.vtt',cueMap:null,lang:'zh',duration:words.length*2}},[],null,
      {theme:'day',fontSize,lineHeight:1.85,topInset:60,bottomInset:58,typography:{font:'sans',layout}})
    // 最上面那一行有哪幾句；沒有就給下面第一句
    window.heard=()=>{
      const main=document.querySelector('main'),bk=main.querySelector('.bk'),box=main.getBoundingClientRect(),range=document.createRange()
      const clip=layout==='pages'?Number(/ (-?[\d.]+)px/.exec(bk.style.clipPath)[1])+bk.getBoundingClientRect().top:0
      const all=[],rows=[]
      const walker=document.createTreeWalker(bk,NodeFilter.SHOW_TEXT)
      for(let n;n=walker.nextNode();){if(!n.data.trim())continue;range.selectNodeContents(n);for(const r of range.getClientRects())if(r.height)rows.push(r)}
      const y=layout==='pages'?Math.min(...rows.filter(r=>r.top>=clip-1.5).map(r=>r.top))+5:box.top+24
      const row=rows.find(r=>r.top<=y&&r.bottom>y)
      if(!row)return null
      let n=0
      for(const e of bk.querySelectorAll('p'))for(let from=0;n<words.length&&e.textContent.indexOf(words[n],from)===from&&from<e.textContent.length;n++){
        range.setStart(e.firstChild,from);range.setEnd(e.firstChild,from+=words[n].length)
        all.push({n,on:[...range.getClientRects()].some(r=>r.top<=y&&r.bottom>y),top:range.getBoundingClientRect().top})
      }
      const on=all.filter(c=>c.on).map(c=>c.n),{cue,sec}=reader.currentPos()
      return {want:on.length?on:[all.find(c=>c.top>y)?.n],cue,sec,short:row.right<box.left+box.width/2,title:!on.length,count:all.length===words.length}
    }
  },[layout,fontSize])
  const bad=[],seen={短行:0,長行:0,小標題:0}
  for(let i=0;i<(layout==='pages'?45:70);i++){
    if(layout==='pages')await p.evaluate(()=>document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:innerWidth*.9,clientY:200,bubbles:true})))
    else await p.evaluate(y=>{document.querySelector('main').scrollTop=y},120+i*37)
    await p.waitForTimeout(layout==='pages'?500:200)
    const at=await p.evaluate(()=>heard())
    if(!at)continue
    assert.ok(at.count,'尺沒有找到每一句')
    if(at.want[0]===undefined)break
    const kind=at.title?'小標題':at.short?'短行':'長行'
    seen[kind]++
    if(!at.want.includes(at.cue)||at.sec!==at.cue*2)bad.push(`第 ${i} 次（${kind}）上面是第 ${at.want} 句，記成第 ${at.cue} 句`)
  }
  t.diagnostic(JSON.stringify(seen))
  assert.ok(seen.短行>=2&&seen.長行>=2,JSON.stringify(seen))
  assert.deepEqual(bad,[],JSON.stringify(seen))
})
// 預覽的圖自己先抓失敗：看得到的預覽不可以滑動，停下來也要接得上
test('翻頁途中預覽的圖先失敗，字不滑動、不漏行',async t=>{
  for(const turns of [2,3,5,6]){
    const p=await slowBook(t,assets,{wait:60000,kinds:['lost']})
    for(let i=0;i<turns;i++){await p.evaluate(()=>tapAt(360));await p.waitForTimeout(700)}
    const a=await linesThenTap(p,360)
    await p.waitForTimeout(40)
    const moved=await p.evaluate(()=>{
      const card=document.querySelector('.card.next'),last=card.querySelector('#p60'),before=last.getBoundingClientRect().top
      for(const i of card.querySelectorAll('img'))i.classList.add('broken')
      document.querySelector('main img').style.height='44px'
      return Math.abs(last.getBoundingClientRect().top-before)
    })
    assert.ok(moved<1,`先翻 ${turns} 頁，預覽滑了 ${moved} 點`)
    await stopped(p)
    const b=await lines(p)
    if(b.first!=null)assert.equal(b.first-a.last,1,`先翻 ${turns} 頁`)
  }
})
// 停著不動時圖才到：第一行不可以換掉，下緣要重算
for(const [kinds,turns] of [[['unknown'],0],[['unknown'],3],[['unknown'],5],[['lost','wide','pair','unknown','tall'],4]])test(`停著等圖到，第一行不變：${kinds.join('、')}，先翻 ${turns} 頁`,async t=>{
  const p=await slowBook(t,assets,{wait:4500,kinds})
  for(let i=0;i<turns;i++){await p.evaluate(()=>tapAt(360));await p.waitForTimeout(280)}
  await p.waitForTimeout(250)
  const a=await lines(p)
  const arrived=()=>p.evaluate(()=>[...document.querySelectorAll('main img')].filter(i=>i.naturalWidth||i.classList.contains('broken')).length)
  assert.equal(await arrived(),0)
  await p.waitForTimeout(6000)
  assert.ok(await arrived()>0)
  assert.equal((await lines(p)).first,a.first)
  assert.equal(await cuts(p),'')
})
// 上下捲動補圖：圖的大小比整張圖早到。中間每一格畫面，眼前第一行都不可以動
for(const tail of [false,true])test('補圖時大小先到，第一行一格都不跳'+(tail?'：上緣是段尾，底下就是缺圖':''),async t=>{
  const raw=Buffer.alloc(260*(400*3+1))
  for(let i=0;i<raw.length;i++)raw[i]=i%1201?i*7919%251:0
  const chunk=(type,data)=>{
    const body=Buffer.concat([Buffer.from(type),data]),out=Buffer.alloc(body.length+8)
    out.writeUInt32BE(data.length);body.copy(out,4);out.writeUInt32BE(crc32(body),body.length+4)
    return out
  }
  const head=Buffer.alloc(13)
  head.writeUInt32BE(400);head.writeUInt32BE(260,4);head.set([8,2],8)
  const png=Buffer.concat([Buffer.from('89504e470d0a1a0a','hex'),chunk('IHDR',head),chunk('IDAT',deflateSync(raw,{level:0})),chunk('IEND',Buffer.alloc(0))])
  const server=createServer((q,a)=>{
    a.writeHead(200,{'content-type':'image/png','content-length':png.length})
    a.write(png.subarray(0,png.length>>1))
    setTimeout(()=>a.end(png.subarray(png.length>>1)),1500)  // WebKit 會先扣住半秒才往下送，要比它久
  })
  await new Promise(done=>server.listen(0,'127.0.0.1',done))
  t.after(()=>{server.closeAllConnections();server.close()})
  const p=await slowBook(t,assets,{wait:10,kinds:['lost'],layout:'scroll',known:false})
  await p.evaluate(()=>{for(const i of document.querySelectorAll('main img'))i.loading='eager'})
  await p.waitForFunction(()=>[...document.querySelectorAll('main img')].every(i=>i.classList.contains('broken')))
  await p.evaluate(tail=>{
    const main=document.querySelector('main'),range=document.createRange()
    main.scrollTop=1500
    if(!tail)return
    // 最後一行不到半行寬、緊接著一張圖的段落，把那一行放到上緣
    for(const e of [...main.querySelectorAll('p[id]')].slice(16)){
      range.selectNodeContents(e)
      const r=[...range.getClientRects()].at(-1)
      if(r.right>innerWidth*.45||!e.nextElementSibling?.querySelector('img'))continue
      window.tailOf=e
      main.scrollTop+=r.top-main.getBoundingClientRect().top-10
      break
    }
  },tail)
  await p.waitForTimeout(400)
  if(tail)assert.ok(await p.evaluate(()=>!!window.tailOf),'沒有這種段落')
  const got=await p.evaluate(async port=>{
    const main=document.querySelector('main'),top=main.getBoundingClientRect().top
    const line=window.tailOf??[...main.querySelectorAll('p[id]')].find(e=>e.getBoundingClientRect().top>=top)
    const images=[...main.querySelectorAll('img')],above=images.filter(i=>i.getBoundingClientRect().bottom<top)
    // App 裡的圖是 tandem: 開頭，測試用的瀏覽器不認得，換成慢慢送的那一台
    for(const [n,i] of images.entries())Object.defineProperty(i,'src',{get:()=>'tandem://local/'+n,set(){this.setAttribute('src',`http://127.0.0.1:${port}/${n}.png`)}})
    const from=line.getBoundingClientRect().top,height=above[0].offsetHeight,seen=[]
    let early=0
    reader.images()
    while(images.some(i=>i.classList.contains('broken'))){
      await new Promise(requestAnimationFrame)
      if(above.some(i=>i.naturalWidth&&i.classList.contains('broken')))early++
      seen.push(Math.round(line.getBoundingClientRect().top-from))
    }
    return {above:above.length,early,height,after:above[0].offsetHeight,moves:[...new Set(seen)]}
  },server.address().port)
  t.diagnostic(JSON.stringify(got))
  assert.ok(got.above>2&&got.early>5,'沒做出大小先到的情形')
  assert.ok(got.after>got.height+100,'圖沒有換上去')
  assert.ok(got.moves.every(y=>Math.abs(y)<=1),'第一行跳了 '+got.moves)
})
// 鄰章的圖知道寬高、來得慢：滑進來那一頁要連圖都在。章首、章尾各有一張，中間也有
for(const [name,x,to,early] of [['往後',360,1,false],['往回',30,0,false],['還沒備好就翻',360,1,true]])test('滑進來的頁不缺圖：'+name,async t=>{
  const p=await page(t,read('reader.js'),true)
  await p.route(base+'/api/img/**',async r=>{
    await new Promise(done=>setTimeout(done,250))
    await r.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="300" height="200"><rect width="300" height="200" fill="teal"/></svg>'})
  })
  await p.evaluate(async at=>{
    const text=n=>Array.from({length:30},(_,i)=>`<p>章${n}第${i}段，清晨的河岸有鳥兒飛過。</p>`).join('')
    const img=(n,i)=>`<p><img loading="lazy" src="/api/img/${n}-${i}.png"></p>`
    window.fetch=async path=>{
      const n=Number(path.split('/').pop()),sizes={}
      for(let i=0;i<3;i++)sizes[`/api/img/${n}-${i}.png`]=[300,200]
      return new Response(JSON.stringify({styles:[],bodyClass:'',inline:'',sizes,html:img(n,0)+text(n)+img(n,1)+text(n)+img(n,2)}))
    }
    window.webkit={messageHandlers:{reader:{postMessage(){}}}}
    window.tapAt=x=>document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:x,clientY:250,bubbles:true}))
    const from=performance.now()
    await reader.start({id:'pic',kind:'epub',chapters:[0,1].map(i=>({title:'章名'+i,chars:900}))},[],{ch:at,frac:at?0:1},
      {theme:'day',fontSize:17,lineHeight:1.85,topInset:20,bottomInset:30,typography:{layout:'pages'}})
    window.took=performance.now()-from
  },x>200?0:1)
  assert.ok(await p.evaluate(()=>took)<240,'第一次打開不等圖')
  if(!early)await p.waitForTimeout(1200)
  // 內文卡或備好的卡一露出來，畫面上的圖就要有內容。章名頁不算
  await p.evaluate(()=>{
    window.blank=0;window.frames=0
    const look=()=>{
      const cards=[document.querySelector('.card.under.next'),window.moved&&document.querySelector('main')].filter(Boolean)
      for(const card of cards)for(const img of card.querySelectorAll('img')){
        const r=img.getBoundingClientRect()
        if(r.bottom<=0||r.top>=innerHeight||r.width<1)continue
        frames++
        if(!img.naturalWidth)blank++
      }
      if(reader.currentPos()?.ch===window.to)window.moved=true
      requestAnimationFrame(look)
    }
    look()
  })
  await p.evaluate(([x,to])=>{window.to=to;tapAt(x)},[x,to])
  await p.waitForTimeout(1500)
  assert.equal(await p.evaluate(()=>reader.currentPos().ch),to)
  assert.ok(await p.evaluate(()=>frames)>3,'沒看到圖')
  assert.equal(await p.evaluate(()=>blank),0)
  await p.waitForFunction(()=>[...document.images].every(i=>i.naturalWidth&&!i.hasAttribute('data-held')),null,{timeout:5000})
})
test('換版只標唯一吻合的原文，重複和消失的引文不畫',async t=>{
  const p=await page(t,read('reader.js'))
  const {items}=await (await fetch(base+'/api/library')).json()
  const item=await (await fetch(base+'/api/item/'+items.find(i=>i.kind==='md').id)).json()
  const actual=await p.evaluate(async item=>{
    window.fetch=async()=>Response.json({html:'<p>插在前面</p><p>原文甲乙原文</p>'})
    const marks=['甲乙','原文','消失'].map((quote,i)=>({id:String(i),ch:0,start:0,end:2,quote,alignmentSource:'舊版',note:'保留'}))
    await reader.start(item,marks,null)
    const text=()=>[...CSS.highlights.get('note')].map(r=>r.toString())
    const initial=text()
    reader.setMarks(marks)
    return [initial,text()]
  },item)
  assert.deepEqual(actual,[['甲乙'],['甲乙']])
})
// 雙欄（眼鏡）。畫面上看得到的段落：在左欄或右欄，不可以有第三欄或切到一半的字
async function columns(t,{width=1280,height=720,fontSize=17,at=null,images=false,css=''}={}){
  const p=await page(t,read('reader.js'),true)
  await p.setViewportSize({width,height})
  if(images)await p.route(base+'/api/img/**',async r=>{
    await new Promise(done=>setTimeout(done,1800))
    await r.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="300" height="400"><rect width="300" height="400" fill="teal"/></svg>'})
  })
  await p.evaluate(async({fontSize,at,images,css})=>{
    window.fetch=async path=>{
      const n=Number(path.split('/').pop())
      const html=Array.from({length:61},(_,i)=>(images&&i%9===4?`<p><img src="/api/img/${n}-${i}.png"></p>`:'')+`<p id="p${i}">章${n}第${i}段，${'清晨的河岸有鳥兒飛過，'.repeat(1+i*7%9)}</p>`).join('')
      return new Response(JSON.stringify({styles:[],bodyClass:'',inline:css,html}))
    }
    window.posts=[]
    window.webkit={messageHandlers:{reader:{postMessage(m){posts.push(m)}}}}
    window.look=(layout='columns',topInset=60)=>({theme:'day',fontSize,lineHeight:1.85,topInset,bottomInset:30,typography:{layout}})
    window.tapAt=x=>document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:x,clientY:300,bubbles:true}))
    window.swipe=async(from,to)=>{
      const main=document.querySelector('main'),send=(type,x)=>{
        const e=new Event(type,{bubbles:true,cancelable:true}),touch={clientX:x,clientY:300}
        Object.assign(e,{touches:type==='touchend'?[]:[touch],changedTouches:[touch]})
        main.dispatchEvent(e)
      }
      send('touchstart',from)
      for(let i=1;i<=5;i++){await new Promise(done=>setTimeout(done,20));send('touchmove',from+(to-from)*i/5)}
      send('touchend',to)
    }
    window.seen=()=>{
      const main=document.querySelector('main'),box=main.getBoundingClientRect(),style=getComputedStyle(main)
      const top=box.top+parseFloat(style.paddingTop),bottom=box.bottom-parseFloat(style.paddingBottom),lefts=new Set(),ids=new Set(),bad=[]
      const range=document.createRange()
      for(const el of main.querySelectorAll('p[id]')){
        range.selectNodeContents(el)
        for(const r of range.getClientRects()){
          if(r.right<=box.left||r.left>=box.right)continue
          ids.add(Number(el.id.slice(1)))
          lefts.add(Math.round(r.left))
          if(r.left<box.left||r.right>box.right||r.top<top-1||r.bottom>bottom+1)bad.push([el.id,r.left,r.right,r.top,r.bottom].join())
        }
      }
      return {flow:document.body.dataset.flow,lefts:[...lefts].sort((a,b)=>a-b),ids:[...ids].sort((a,b)=>a-b),bad}
    }
    const chapters=[0,1].map(i=>({title:'章'+i,chars:3000}))
    await reader.start({id:'cols',kind:'epub',chapters},[],at,look())
  },{fontSize,at,images,css})
  await p.waitForTimeout(400)
  return p
}
const neat=(s,why)=>{
  assert.equal(s.flow,'cols',why)
  assert.deepEqual(s.bad,[],why+'：字被切到')
  const starts=s.lefts.filter((x,i)=>!i||x-s.lefts[i-1]>80)  // 縮排的行首不算另一欄
  assert.ok(starts.length>=1&&starts.length<=2,why+'：看到 '+s.lefts+' 這幾欄')
}
for(const [width,height,fontSize,css] of [[1280,720,17,''],[820,600,17,''],[1000,700,30,''],[2200,1100,17,''],[1280,720,20,'.bk{padding:0 30px;margin:0 5%}']])
test(`雙欄一路翻到章尾，不漏段、不露第三欄：${width}×${height} 字${fontSize}${css&&' 書本自己有留白'}`,async t=>{
  const p=await columns(t,{width,height,fontSize,css})
  const all=new Set(),first=await p.evaluate(()=>seen())
  assert.equal(first.lefts.length,2)
  let turns=0,last
  for(;turns<60;turns++){
    last=await p.evaluate(()=>seen())
    neat(last,'第 '+turns+' 頁')
    for(const id of last.ids){assert.ok(!all.size||id<=Math.max(...all)+1,'跳過了段落');all.add(id)}
    if(await p.evaluate(()=>{const m=document.querySelector('main');return m.scrollLeft>=m.scrollWidth-m.clientWidth-1}))break
    await p.evaluate(()=>tapAt(innerWidth-60))
    await p.waitForTimeout(420)
  }
  assert.ok(turns>0&&all.size===61,`翻 ${turns} 次，看到 ${all.size} 段`)
  await p.evaluate(()=>tapAt(innerWidth-60))
  await p.waitForTimeout(600)
  assert.equal(await p.evaluate(()=>reader.currentPos().ch),1,'章尾再翻要到下一章')
  neat(await p.evaluate(()=>seen()),'下一章')
  await p.evaluate(()=>tapAt(60))
  await p.waitForTimeout(600)
  assert.equal(await p.evaluate(()=>reader.currentPos().ch),0)
  assert.deepEqual((await p.evaluate(()=>seen())).ids,last.ids,'往回翻要停在上一章最後一頁')
})
// 左欄最上面是上一段的短尾巴時，也要記到那個尾巴，不可以記成下一段
test('雙欄記的位置就是左欄第一個字',async t=>{
  const p=await columns(t)
  let tails=0
  for(let i=0;i<5;i++){
    const [off,want,tail]=await p.evaluate(()=>{
      const main=document.querySelector('main'),box=main.getBoundingClientRect(),walk=document.createTreeWalker(main.querySelector('.bk'),NodeFilter.SHOW_TEXT),range=document.createRange()
      let k=0
      for(let n;n=walk.nextNode();)for(let j=0;j<n.length;j++){
        if(!/[\p{L}\p{N}]/u.test(n.data[j]))continue
        range.setStart(n,j);range.setEnd(n,j+1)
        if(range.getBoundingClientRect().left>=box.left)return [reader.currentPos().off,k,j>0]
        k++
      }
    })
    assert.equal(off,want,'第 '+i+' 頁');tails+=tail
    await p.evaluate(()=>tapAt(1200));await p.waitForTimeout(450)
  }
  assert.ok(tails>0,'沒遇到段落尾巴')
})
test('雙欄左右滑翻一頁，滑一點點不翻',async t=>{
  const p=await columns(t),a=await p.evaluate(()=>seen())
  await p.evaluate(()=>swipe(700,680));await p.waitForTimeout(400)
  assert.deepEqual(await p.evaluate(()=>seen()),a)
  await p.evaluate(()=>swipe(800,500));await p.waitForTimeout(400)
  const b=await p.evaluate(()=>seen())
  neat(b,'往後');assert.ok(b.ids[0]>=a.ids.at(-1))
  await p.evaluate(()=>swipe(500,800));await p.waitForTimeout(400)
  assert.deepEqual(await p.evaluate(()=>seen()),a)
})
test('雙欄：拉窄變單欄、拉寬變回來，收放上下列、換閱讀方式、重開，都看得到同一段',async t=>{
  const p=await columns(t)
  for(let i=0;i<2;i++){await p.evaluate(()=>tapAt(1200));await p.waitForTimeout(450)}
  const pos=await p.evaluate(()=>reader.currentPos())
  const key=await p.evaluate(()=>seen().ids[0])
  const here=async(why,flow='cols')=>{
    await p.waitForTimeout(500)
    const s=await p.evaluate(()=>seen())
    assert.equal(s.flow,flow,why)
    if(flow==='cols')neat(s,why)
    else assert.equal(await p.evaluate(()=>document.querySelectorAll('.card.under.next').length),0)
    assert.ok(await p.evaluate(off=>{const now=reader.currentPos();return Math.abs(now.off-off)},pos.off)<900,why)
    assert.ok(s.ids.includes(key),why+'：看不到第 '+key+' 段，現在是 '+s.ids)
  }
  for(let i=0;i<4;i++){
    await p.evaluate(()=>reader.apply(look('columns',0)));await here('收起上列')
    await p.evaluate(()=>reader.apply(look('columns',60)));await here('放出上列')
    assert.equal(await p.evaluate(()=>reader.currentPos().off),pos.off,'一直收放不可以往回退')
  }
  await p.setViewportSize({width:780,height:720});await here('拉窄','page')
  await p.setViewportSize({width:1280,height:720});await here('拉寬')
  await p.evaluate(()=>reader.apply(look('scroll')));await here('改捲動','y')
  await p.evaluate(()=>reader.apply(look()));await here('改回雙欄')
  const q=await columns(t,{at:pos})
  assert.ok((await q.evaluate(()=>seen())).ids.includes(key),'重開')
})
test('雙欄：圖晚到，眼前的段落還在、版面不歪',async t=>{
  const p=await columns(t,{images:true})
  await p.waitForTimeout(700)
  for(let i=0;i<2;i++){await p.evaluate(()=>tapAt(1200));await p.waitForTimeout(300)}
  const first=await p.evaluate(()=>{const {off}=reader.currentPos();return off})
  await p.waitForFunction(()=>[...document.querySelectorAll('main img')].every(i=>i.naturalWidth),null,{timeout:8000})
  await p.waitForTimeout(500)
  neat(await p.evaluate(()=>seen()),'圖到了')
  const now=await p.evaluate(()=>reader.currentPos().off)
  t.diagnostic(`圖到之前 ${first}，之後 ${now}`)
  assert.ok(now<=first&&first-now<900)
})
test('雙欄跟讀：唸到下一頁自己翻過去，往前翻走就不搶，按回來才回去',async t=>{
  const p=await page(t,read('reader.js'))
  await p.setViewportSize({width:900,height:420})
  const {items}=await (await fetch(base+'/api/library')).json()
  const item=await (await fetch(base+'/api/item/'+items.find(i=>i.kind==='epub'&&i.audio).id)).json()
  await p.evaluate(async item=>{
    window.posts=[];window.webkit={messageHandlers:{reader:{postMessage(m){posts.push(m)}}}}
    await reader.start(item,[],null,{theme:'day',fontSize:30,lineHeight:1.85,topInset:60,bottomInset:30,typography:{layout:'columns'}})
    window.now=()=>{const [r]=CSS.highlights.get('now'),b=r.getBoundingClientRect();return {on:b.right>0&&b.left<innerWidth,left:document.querySelector('main').scrollLeft,ch:reader.currentPos().ch}}
  },item)
  await p.waitForTimeout(300)
  assert.equal(await p.evaluate(()=>document.body.dataset.flow),'cols')
  let turns=0,before=0,cue=0
  for(;cue<12&&turns<1;cue++){
    await p.evaluate(i=>reader.listen(i,true),cue);await p.waitForTimeout(150)
    const s=await p.evaluate(()=>now())
    assert.ok(s.on,'第 '+cue+' 句要看得到')
    if(s.left!==before||s.ch)turns++
    before=s.left
  }
  assert.equal(turns,1,'要翻過頁')
  const home=await p.evaluate(()=>now())
  await p.waitForTimeout(500)
  await p.evaluate(()=>document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:60,clientY:200,bubbles:true})))
  await p.waitForTimeout(700)
  assert.ok(await p.evaluate(()=>posts.filter(x=>'away'in x).at(-1)?.away),'翻走了要說')
  assert.equal(await p.evaluate(()=>now().on),false)
  await p.evaluate(()=>reader.back());await p.waitForTimeout(500)
  const back=await p.evaluate(()=>now());assert.ok(back.on);assert.equal(back.left,home.left)
})
// 「頁面」設定：每一項都要真的改到版面，換設定時還停在原來那一段
for(const layout of ['scroll','pages','columns'])test('頁面設定改得到內文，也停在原段：'+layout,async t=>{
  const p=await columns(t,{css:":where([data-bookstyle='on']) .bk{color:rgb(1,2,3)} :where([data-bookstyle='on']) .bk p{font-size:12px}"})
  const set=o=>p.evaluate(o=>{const s=look(o.layout);Object.assign(s.typography,o);reader.apply(s)},{layout,...o})
  await set({});await p.waitForTimeout(400)
  await p.evaluate(()=>reader.jump(0,{ch:0,off:900}));await p.waitForTimeout(400)
  const at=await p.evaluate(()=>reader.currentPos().off)
  const read=()=>p.evaluate(()=>{
    const main=document.querySelector('main'),bk=main.querySelector('.bk'),s=getComputedStyle(document.querySelector('#p20')),c=getComputedStyle(bk)
    const wide=[...document.querySelector('#p20').getClientRects()][0].width
    return {pad:parseFloat(getComputedStyle(main).paddingLeft),wide,gap:parseFloat(s.marginBottom),indent:s.textIndent,align:s.textAlign,color:c.color,size:s.fontSize}
  })
  const base=await read(),stay=async why=>{
    await p.waitForTimeout(400)
    const s=await p.evaluate(off=>({...seen(),off:reader.currentPos().off}),at)
    if(layout==='columns')neat(s,why)
    assert.ok(Math.abs(s.off-at)<250,`${why}：從 ${at} 跑到 ${s.off}`)
  }
  assert.equal(base.size,'17px','預設不套書自己的字級')
  await set({pad:96});await stay('留白');assert.ok((await read()).pad>=94)
  await set({pad:0});await stay('不留白');if(layout!=='columns')assert.equal((await read()).pad,0)
  await set({measure:'narrow'});await stay('短')
  const short=(await read()).wide;assert.ok(Math.abs(short-28*17)<3,'短：'+short)
  await set({measure:'wide'});await stay('長');assert.ok((await read()).wide>short+50)
  await set({spacing:2});await stay('段距');assert.equal((await read()).gap,34)
  await set({spacing:0});await stay('沒有段距');assert.equal((await read()).gap,0)
  await set({indent:'on'});await stay('縮排');assert.equal((await read()).indent,'34px')
  await set({align:'justify'});await stay('對齊');assert.equal((await read()).align,'justify')
  await set({bookStyle:true});await p.waitForTimeout(300)
  const book=await read();assert.equal(book.color,'rgb(1, 2, 3)');assert.equal(book.size,'12px')
  await set({});await stay('全部改回來');assert.deepEqual(await read(),base)
})
for(const layout of ['pages','columns'])test('翻頁選直接換：點和滑都沒有中間畫面，改回滑動又會動：'+layout,async t=>{
  const p=await columns(t)
  const set=async pageAnim=>{await p.evaluate(([layout,pageAnim])=>{const s=look(layout);s.typography.pageAnim=pageAnim;reader.apply(s)},[layout,pageAnim]);await p.waitForTimeout(500)}
  // 翻一次，每一格記下捲到哪、卡片有沒有在滑
  const turn=(act,...args)=>p.evaluate(async([act,args])=>{
    const main=document.querySelector('main'),at=()=>main.scrollTop+main.scrollLeft,from=at(),mid=new Set();let slid=false,going=true
    const look=()=>{mid.add(at());slid||=!!document.querySelector('.card.next')||main.getAnimations().length>0;if(going)requestAnimationFrame(look)}
    look();await window[act](...args)
    await new Promise(done=>setTimeout(done,500));going=false
    return {from,to:at(),between:[...mid].filter(x=>x!==from&&x!==at()).length,slid}
  },[act,args])
  await set(false)
  for(const [act,...args] of [['tapAt',1200],['swipe',800,500],['tapAt',60]]){
    const s=await turn(act,...args)
    assert.notEqual(s.to,s.from,act+' 要翻頁');assert.equal(s.between,0,act);assert.equal(s.slid,false,act)
  }
  await p.evaluate(()=>reader.jump(0,{frac:1}));await p.waitForTimeout(300)
  await p.evaluate(()=>tapAt(1200));await p.waitForTimeout(500)
  assert.equal(await p.evaluate(()=>reader.currentPos().ch),1,'章尾要到下一章')
  await set(true)
  const s=await turn('tapAt',1200)
  assert.notEqual(s.to,s.from);assert.ok(s.slid||s.between>0,'改回滑動要會動')
})

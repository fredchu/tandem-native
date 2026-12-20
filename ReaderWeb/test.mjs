import {webkit} from 'playwright'
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const assets='../Packages/TandemKit/Sources/TandemKit/Reader/'
const base='http://127.0.0.1:'+Number(process.env.PORT||18768)
const read=name=>readFileSync(assets+name,'utf8')
async function page(t,script){
  const browser=await webkit.launch()
  t.after(()=>browser.close())
  const p=await browser.newPage({viewport:{width:390,height:650}})
  await p.route('**/*',r=>r.request().url().startsWith(base+'/api/')?r.continue():r.abort())
  await p.goto(base+'/api/library')
  await p.setContent(read('index.html').replace(/<script.*?<\/script>/g,'').replace('<link rel="stylesheet" href="reader.css">','<style>'+read('reader.css')+'</style>'))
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
      for(const k of ['ch','off','ctx'])assert.deepEqual(x[k],y[k],JSON.stringify({title:item.title,i,x,y}))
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

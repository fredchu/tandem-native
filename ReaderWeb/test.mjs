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

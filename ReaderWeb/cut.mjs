// 單欄翻頁的斷頁：翻完後直接量正式那張卡，任何一行都不可以被切半，也不可以平白空一塊。
// 用法：import {slowBook,cuts} from './cut.mjs'。assets 可以換成別版的 Reader 資料夾來對照。
import {webkit} from 'playwright'
import {readFileSync} from 'node:fs'

// 圖：寬圖、很高的圖、小圖、同一段並排兩張、夾在字中間、沒有檔案的、不知道寬高的
const shapes=[[1200,800],[600,1800],[120,90],[500,1500],[300,40]]
const draw=(w,h)=>`<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><rect width="${w}" height="${h}" fill="teal"/></svg>`
export async function slowBook(t,assets,{wait=1500,kinds=['wide','tall','small','pair','inline','lost','unknown'],at=null,layout='pages',known=true,count=70}={}){
  const browser=await webkit.launch()
  t.after(()=>browser.close())
  const p=await browser.newPage({viewport:{width:390,height:700}})
  const sizes={},img=(name,shape)=>{if(shape&&known)sizes[`/api/img/${name}.png`]=shape;return `<img loading="lazy" src="/api/img/${name}.png">`}
  const one=(kind,i)=>({
    wide:()=>`<p>${img('0-'+i,shapes[0])}</p>`,tall:()=>`<p>${img('1-'+i,shapes[1])}</p>`,small:()=>`<p>${img('2-'+i,shapes[2])}</p>`,
    pair:()=>`<p>${img('3-'+i,shapes[3])}${img('3-'+i+'b',shapes[3])}</p>`,inline:()=>`<p>前面的字${img('4-'+i,shapes[4])}後面的字，${'水面很亮。'.repeat(9)}</p>`,
    lost:()=>`<p>${img('lost-'+i,shapes[0])}</p>`,unknown:()=>`<p>${img('2-u'+i,null)}</p>`,
  })[kind]()
  const html=Array.from({length:count},(_,i)=>`<p id="p${i}">第${i}段清晨的河岸有鳥兒飛過，${'水面很亮，船慢慢靠岸。'.repeat(i%5+1)}</p>`+(i%2?'':one(kinds[i/2%kinds.length],i))).join('')
  await p.route('http://reader.test/**',async r=>{
    const path=new URL(r.request().url()).pathname.slice(1)
    if(path.startsWith('api/md/'))return r.fulfill({json:{html,sizes}})
    if(path.startsWith('api/img/')){
      await new Promise(done=>setTimeout(done,wait))
      const name=path.split('/').pop()
      if(name.startsWith('lost'))return r.fulfill({status:404,body:''}).catch(()=>{})
      return r.fulfill({body:draw(...shapes[name[0]]),contentType:'image/svg+xml',headers:{'cache-control':'no-store'}}).catch(()=>{})  // App 裡的圖沒有快取，複製品會重讀
    }
    const body=readFileSync(assets+path)
    await r.fulfill({body:path==='index.html'?body.toString().replace(/<meta http-equiv.*?>/,''):body,
      contentType:{html:'text/html',css:'text/css',js:'text/javascript'}[path.split('.').pop()]??'font/woff2'})
  })
  await p.goto('http://reader.test/index.html')
  await p.evaluate(async([at,layout])=>{
    window.look={theme:'day',fontSize:17,lineHeight:1.85,topInset:60,bottomInset:58,typography:{font:'sans',layout}}
    window.tapAt=x=>document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:x,clientY:250,bubbles:true}))
    // 正式卡的尺。行與圖的方框全部列出來，不靠引擎的座標找法
    window.measure=()=>{
      const main=document.querySelector('main'),bk=main.querySelector('.bk'),r=main.getBoundingClientRect(),cs=getComputedStyle(main)
      const top=r.top+parseFloat(cs.paddingTop),bottom=r.bottom-parseFloat(cs.paddingBottom),half=(bottom-top)/2
      const y=bk.getBoundingClientRect().top,edge=[...bk.style.clipPath.matchAll(/ (-?[\d.]+)px/g)].map(x=>Number(x[1])+y)
      const boxes=[],walker=document.createTreeWalker(bk,NodeFilter.SHOW_TEXT),range=document.createRange()
      for(let n;n=walker.nextNode();){
        if(!n.data.trim())continue
        range.selectNodeContents(n)
        for(const c of range.getClientRects())boxes.push([c.top,c.bottom,n.data.slice(0,8)])
      }
      for(const i of bk.querySelectorAll('img')){const c=i.getBoundingClientRect();boxes.push([c.top,c.bottom,i.getAttribute('src')])}
      const at=y=>boxes.filter(([a,b])=>b-a>0&&b-a<=half&&a<y-1&&b>y+1)
      const over=at(bottom),under=at(top)
      return {scroll:main.scrollTop,end:main.scrollTop>=main.scrollHeight-main.clientHeight-2,
        shown:[edge[0],edge[2]],want:[under.length?Math.max(...under.map(b=>b[1])):top,over.length?Math.min(...over.map(b=>b[0])):bottom],
        cut:[...at(edge[0]),...at(edge[2])].map(b=>b[2]+' '+b[0].toFixed(1)+'~'+b[1].toFixed(1)),
        // 往後翻要從被切的那一行開始
        next:main.scrollTop+(over.length?Math.min(...over.map(b=>b[0])):bottom)-top}
    }
    window.linesNow=()=>{
      const m=measure(),walker=document.createTreeWalker(document.querySelector('main .bk'),NodeFilter.SHOW_TEXT),range=document.createRange(),seen=[]
      let at=-1
      for(let n;n=walker.nextNode();){
        if(!n.data.trim())continue
        range.selectNodeContents(n)
        let last=-1e9
        for(const c of range.getClientRects()){
          if(c.top-last>3){at++;last=c.top}
          if(c.top>=m.shown[0]-1.5&&c.bottom<=m.shown[1]+1.5)seen.push(at)
        }
      }
      return {first:seen[0],last:seen.at(-1)}
    }
    // 圖剛到、還沒重排的那一瞬間，量到的不是螢幕上的樣子。等排好再量
    const body=document.querySelector('main .bk')
    let seen=0
    new ResizeObserver(()=>{seen=body.offsetHeight}).observe(body)
    window.drawn=async()=>{for(let i=0;i<60&&body.offsetHeight!==seen;i++)await new Promise(done=>setTimeout(done,8))}
    await reader.start({id:'a',kind:'md',title:'慢圖',chapters:[],settings:{}},[],at,look)
  },[at,layout])
  return p
}
// 這一頁完整看得到的第一行和最後一行，是整章的第幾行字。圖大小變了，行的編號不變
export const lines=p=>p.evaluate(async()=>{await drawn();return linesNow()})
// 量完同一刻就翻頁。分兩次做的話，中間剛好有圖到，這一頁會多排幾行，量到的最後一行就過期了
export const linesThenTap=(p,x)=>p.evaluate(async x=>{await drawn();const now=linesNow();tapAt(x);return now},x)
// 等翻頁的動畫真的跑完、補的重排也做完。回答：剛才還在動嗎
export const stopped=p=>p.evaluate(async()=>{
  const busy=!!document.querySelector('.card.next')
  for(let i=0;i<100&&document.querySelector('.card.next');i++)await new Promise(done=>setTimeout(done,20))
  await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)))
  return busy
})
// 現在這一頁哪裡不對。空字串＝沒事
export async function cuts(p){
  const m=await p.evaluate(()=>measure())
  const out=[]
  if(m.cut.length)out.push('切到 '+m.cut.join('、'))
  if(Math.abs(m.shown[1]-m.want[1])>2)out.push(`底下該到 ${m.want[1].toFixed(0)}，只到 ${m.shown[1].toFixed(0)}`)
  if(Math.abs(m.shown[0]-m.want[0])>2)out.push(`上面該從 ${m.want[0].toFixed(0)}，卻從 ${m.shown[0].toFixed(0)}`)
  return out.join('；')
}

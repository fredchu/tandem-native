// 兩頁中間有沒有縫：同一次滑動，用舊尺、新尺、錄影三種方法量。PORT=18791 node flip-ruler.mjs
// 舊尺＝先量原頁再量隔壁頁；慢手＝兩次中間故意停 3 毫秒；真縫＝故意把隔壁頁的動畫錯開 12 毫秒
import {webkit} from 'playwright'
import {readFileSync,mkdirSync,readdirSync} from 'node:fs'
import {execFileSync} from 'node:child_process'
const assets='../Packages/TandemKit/Sources/TandemKit/Reader/',read=n=>readFileSync(assets+n,'utf8')
for(const [name,slow,shift] of [['原樣',0,0],['慢手',3,0],['真縫',0,12]]){
  const dir='../build/ruler-'+name;mkdirSync(dir,{recursive:true})
  const browser=await webkit.launch(),size={width:390,height:650}
  const context=await browser.newContext({viewport:size,recordVideo:{dir,size}}),p=await context.newPage()
  await p.setContent(read('index.html').replace(/<script.*?<\/script>/g,'').replace(/<meta http-equiv.*?>/,'').replace('<link rel="stylesheet" href="reader.css">','<style>'+read('reader.css')+'</style>'))
  await p.evaluate(read('reader.js'))
  const out=await p.evaluate(async([slow,shift])=>{
    const wait=ms=>new Promise(d=>setTimeout(d,ms))
    window.fetch=async path=>new Response(JSON.stringify({styles:[],bodyClass:'',inline:'',html:'<p>短章'+path.split('/').pop()+'，清晨的河岸。</p>'}))
    await reader.start({id:'short',kind:'epub',chapters:Array.from({length:6},(_,i)=>({title:'章名'+i,chars:9}))},[],null,{theme:'day',fontSize:17,lineHeight:1.85,topInset:20,bottomInset:30,typography:{layout:'pages'}})
    // 兩頁都塗藍，縫底下的紙塗紅：錄影裡出現紅色直條就是真的露縫
    const s=document.createElement('style');s.textContent='.card,.card *{background:#00f!important;color:#00f!important}.sheet{background:#f00!important}';document.head.append(s)
    const left=c=>c.getBoundingClientRect().left,off=(x,y)=>Math.abs(Math.abs(x-y)-390)
    const r={frames:0,old:0,oldBad:0,fresh:0,freshBad:0,lost:0,starts:0,tries:0}
    const see=()=>{
      requestAnimationFrame(see)
      if(!document.getAnimations().length)return
      const m=document.querySelector('main'),n=document.querySelector('.next')
      if(!n){r.lost++;return}
      r.frames++
      const [a,c]=[m,n].map(e=>e.getAnimations()[0])
      if(shift&&!c.shifted&&c.startTime!=null){c.shifted=true;c.startTime+=shift}
      if(a?.startTime!=null&&c?.startTime!=null)r.starts=Math.max(r.starts,Math.abs(a.startTime-c.startTime))
      const x=left(m);for(const t=performance.now();slow&&performance.now()-t<slow;);const o=off(x,left(n))
      r.old=Math.max(r.old,o);if(o>=1)r.oldBad++
      let g=Infinity
      for(let i=0;i<50;i++){r.tries=Math.max(r.tries,i+1);const x=left(m),y=left(n);if(left(m)===x){g=off(x,y);break}}
      r.fresh=Math.max(r.fresh,g);if(g>=1)r.freshBad++
    }
    await wait(400);see()
    for(let k=0;k<12;k++)for(const x of [360,30])for(let i=0;i<4;i++){document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:x,clientY:250,bubbles:true}));await wait(330)}
    return r
  },[slow,shift])
  const video=p.video();await context.close();const file=await video.path();await browser.close()
  const raw=execFileSync('ffmpeg',['-v','error','-i',file,'-vf','crop=390:2:0:300,format=rgb24','-fps_mode','passthrough','-f','rawvideo','-'],{maxBuffer:2e9}),n=390*2*3
  // 錄影縮小過，右邊留灰邊。縫寬＝整條紅色加起來有幾點；卡片邊緣落在半點時，本來就會透出不到 1 點的細線
  const widths=[]
  for(let f=0;f<raw.length/n;f++){
    let w=0;for(let x=0;x<390;x++){const i=f*n+x*3;if(raw[i+1]<60)w+=raw[i]/255}
    widths.push(w)
  }
  const count=k=>widths.filter(w=>w>=k).length
  console.log(name,JSON.stringify({...out,old:+out.old.toFixed(2),fresh:+out.fresh.toFixed(4)}),'錄影',widths.length,'格，縫滿 1 點的',count(1),'格、滿 3 點的',count(3),'格，最寬',Math.max(...widths).toFixed(2),'點')
}

// 人停著不動，圖這時才到：第一行要還是同一行
import {slowBook,cuts} from './cut.mjs'
const assets=process.argv[2]
const first=p=>p.evaluate(()=>{
  const m=measure(),bk=document.querySelector('main .bk'),walker=document.createTreeWalker(bk,NodeFilter.SHOW_TEXT),range=document.createRange()
  let at=-1
  for(let n;n=walker.nextNode();){
    if(!n.data.trim())continue
    range.selectNodeContents(n)
    let last=-1e9
    for(const c of range.getClientRects()){
      if(c.top-last>3){at++;last=c.top}
      if(c.top>=m.shown[0]-1.5)return {at,top:Math.round(c.top-m.shown[0]),text:n.data.slice(0,6)}
    }
  }
})
let bad=0,all=0
for(const kinds of [['unknown'],['lost'],['pair'],['lost','wide','pair','unknown','tall']])
for(const flips of [0,1,2,3,4,5,6,7,8]){
  const after=[]
  const p=await slowBook({after:f=>after.push(f)},assets,{wait:4500,kinds})
  for(let i=0;i<flips;i++){await p.evaluate(()=>tapAt(360));await p.waitForTimeout(280)}
  await p.waitForTimeout(250)
  const a=await first(p),early=await p.evaluate(()=>[...document.querySelectorAll('main img')].filter(i=>i.naturalWidth||i.classList.contains('broken')).length)
  await p.waitForTimeout(6000)
  const b=await first(p),c=await cuts(p)
  all++
  if(a.at!==b.at||(c&&!/4-\d+\.png/.test(c))||early){bad++;console.log(kinds.join(),'翻',flips,'先到的圖',early,'前',JSON.stringify(a),'後',JSON.stringify(b),c)}
  await after[0]()
}
console.log('共',all,'跑掉',bad)

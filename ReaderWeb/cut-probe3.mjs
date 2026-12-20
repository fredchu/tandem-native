// 查兩個疑點：切行會不會一直留著；圖在翻頁途中到時，有沒有漏掉或重複文字
import {slowBook,cuts} from './cut.mjs'
const assets=process.argv[2]
// 每一行字的身分：第幾個文字節點的第幾行。圖大小變了也不會變
const line=(p,which)=>p.evaluate(which=>{
  const m=measure(),main=document.querySelector('main'),bk=main.querySelector('.bk')
  const walker=document.createTreeWalker(bk,NodeFilter.SHOW_TEXT),range=document.createRange(),all=[]
  for(let n,i=0;n=walker.nextNode();i++){
    if(!n.data.trim())continue
    range.selectNodeContents(n)
    let last=-1e9,k=-1
    for(const c of range.getClientRects()){if(c.top-last>3){k++;last=c.top};all.push([i*100+k,c.top,c.bottom])}
  }
  // 最後一行完整看得到的字，或第一行完整看得到的字
  const seen=all.filter(([,a,b])=>a>=m.shown[0]-1.5&&b<=m.shown[1]+1.5).map(x=>x[0])
  return {first:seen[0],last:seen.at(-1),order:[...new Set(all.map(x=>x[0]))]}
},which)
let flips=0,flash=0,stay=0,skip=0,again=0
for(const kinds of [['lost'],['pair'],['unknown'],['wide'],['lost','wide','pair','unknown','tall']])
for(const wait of [300,500,700,900,1100,1300,1500,1700]){
  const after=[]
  const p=await slowBook({after:f=>after.push(f)},assets,{wait,kinds})
  for(const x of [360,360,360,360,360,360,360,30,30,30]){
    const a=await line(p)
    await p.evaluate(x=>tapAt(x),x)
    await p.waitForTimeout(260)
    flips++
    if(await cuts(p)){
      await p.waitForTimeout(150)
      const still=await cuts(p)
      if(still&&!/4-\d+\.png/.test(still)){stay++;console.log('留著',kinds.join(),wait,still)}else flash++
    }
    const b=await line(p)
    if(x>200&&a.last!=null&&b.first!=null){
      const gap=b.order.indexOf(b.first)-b.order.indexOf(a.last)
      if(gap>1){skip++;console.log('漏',kinds.join(),wait,gap-1,'行')}
      if(gap<1){again++;console.log('重複',kinds.join(),wait,1-gap,'行')}
    }
  }
  await after[0]()
}
console.log('翻頁',flips,'一閃',flash,'留著',stay,'漏字',skip,'重複',again)

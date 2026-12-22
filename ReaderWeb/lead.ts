import type {Book} from './upstream/src/reader/engine'
import {offsetAt,rangeOf,type buildIndex} from './upstream/src/reader/textindex'

// 單欄翻頁：遮罩之後，這一頁最上面的東西。k＝第幾個字；比那行字更上面還有圖，就連 img 一起給
export function lead(root:HTMLElement,{nodes,ni,off,T}:ReturnType<typeof buildIndex>,clip=root.style.clipPath){
  const top=root.getBoundingClientRect().top+Number(/ (-?[\d.]+)px/.exec(clip)?.[1]??0)-1.5
  const r=document.createRange()
  // 從第 k 個字起，第一個沒藏起來的字（雙語只看一種時，另一種量不到）
  const at=(k:number)=>{
    for(;k<T.length;k++){
      r.setStart(nodes[ni[k]],off[k])
      r.setEnd(nodes[ni[k]],off[k]+1)
      const box=r.getBoundingClientRect()
      if(box.height)return {k,y:box.top}
    }
    return {k:T.length-1,y:Infinity}
  }
  let lo=0,hi=T.length
  while(lo<hi){const mid=(lo+hi)>>1;if(at(mid).y>=top)hi=mid;else lo=mid+1}
  const {k,y}=at(lo)
  const img=[...root.querySelectorAll('img')].findIndex(img=>{const box=img.getBoundingClientRect();return box.height&&box.top>=top&&box.top<y-1})
  return {k,img}
}
// 雙欄：左欄最上面那個字。欄一直往右長，字越後面越靠右，找第一個不在左欄左邊的
function leadCols({root,host}:Book,ix:ReturnType<typeof buildIndex>){
  const left=host.getBoundingClientRect().left+parseFloat(getComputedStyle(host).paddingLeft)-1
  let lo=0,hi=ix.T.length-1
  while(lo<hi){
    const mid=(lo+hi)>>1
    let k=mid,box:DOMRect|undefined
    for(;k<hi;k++){box=rangeOf(ix,k,k+1)?.getBoundingClientRect();if(box?.height)break}  // 藏起來的字量不到
    if(k>=hi||box!.left>=left)hi=mid;else lo=k+1
  }
  return lo
}
// 雙欄：第 k 個字在不在眼前這一頁
export function onPage(book:Book,k:number){
  const box=book.ix&&rangeOf(book.ix,k,k+1)?.getBoundingClientRect(),card=book.host.getBoundingClientRect()
  return !!box?.height&&box.left>=card.left&&box.right<=card.right
}
// 讀到第幾個字。引擎拿這一行正中間去問：單欄翻頁的第一行常是上一段的尾巴，只有幾個字，中間是空的，會答成下一段
export function topOff(book:Book){
  const clip=book.flow==='page'&&book.ix?.T.length?book.root.style.clipPath:''
  if(clip)return lead(book.root,book.ix!,clip).k
  if(book.flow==='cols'&&book.ix?.T.length)return leadCols(book,book.ix)
  const {off}=book.topPos()
  if(book.flow!=='y'||!book.ix)return off
  // 上下捲動也會答成下一段：答的字在那一點下面，前一個字才在那一行。這時改記那一行的第一個字。
  // 中英對照只顯示一種時，藏起來的字量不到大小（高度 0、位置 0），要跳過，不然會被當成在那一點上面
  const {y}=book.readPoint(),seen=(k:number)=>{const r=rangeOf(book.ix!,k,k+1)?.getBoundingClientRect();return r&&r.height?r:null}
  let k=off
  while(k<book.ix.T.length-1&&!seen(k))k++
  const r=seen(k)
  if(!r)return off
  if(r.top<=y)return k
  for(let j=k-1;j>=0;j--){
    const p=seen(j)
    if(!p)continue
    if(p.top>y||p.bottom<=y)break
    k=j
  }
  return k
}
// 讀到第幾句聲音，下次從那裡唸。引擎也是問正中間：答的字不在最上面那一行時，改用那一行的第一個字。
// 那個字不唸（小標題）時引擎會退回前一句，改成下面第一句；中間有對不上原文的句子就從它開始，不跳過
export function topSound(book:Book,off=topOff(book)){
  const i=book.topCue()
  if(i<0||!book.ix||!book.aix||book.flow==='vrl')return i
  const box=(k:number)=>rangeOf(book.ix!,k,k+1)?.getBoundingClientRect(),line=box(off),middle=book.topPos().off,asked=box(middle)
  if(!line)return i
  // 問到的字藏起來（中英對照只顯示一種）時量不到大小，不算在那一行
  const at=asked&&asked.height&&asked.top<line.bottom&&asked.bottom>line.top?middle:off
  const k=offsetAt(book.aix,book.ix.nodes[book.ix.ni[at]],book.ix.off[at]),now=book.spans[i-book.cueFrom]
  if(at===middle&&now&&now[0]<=k&&now[1]>k)return i
  let j=book.spans.findIndex(s=>s&&s[1]>k)
  if(j<0)return i
  if(book.spans[j]![0]>k)while(j&&!book.spans[j-1])j--
  return book.cueFrom+j
}
// 讓正式卡從那一行（或那張圖）開始
export function startAt(book:Book,{k,img}:{k:number,img:number}){
  const picture=book.root.querySelectorAll('img')[img]
  if(!picture)return book.scrollToOff(k)
  const r=document.createRange()
  r.selectNode(picture)
  book.scrollToRange(r,'top',false)
}

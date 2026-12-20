import type {Book} from './upstream/src/reader/engine'
import type {buildIndex} from './upstream/src/reader/textindex'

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
// 讀到第幾個字。引擎拿這一行正中間去問：單欄翻頁的第一行常是上一段的尾巴，只有幾個字，中間是空的，會答成下一段
export function topOff(book:Book){
  const clip=book.flow==='page'&&book.ix?.T.length?book.root.style.clipPath:''
  return clip?lead(book.root,book.ix!,clip).k:book.topPos().off
}
// 讓正式卡從那一行（或那張圖）開始
export function startAt(book:Book,{k,img}:{k:number,img:number}){
  const picture=book.root.querySelectorAll('img')[img]
  if(!picture)return book.scrollToOff(k)
  const r=document.createRange()
  r.selectNode(picture)
  book.scrollToRange(r,'top',false)
}

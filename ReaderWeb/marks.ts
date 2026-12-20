import type {Book, Mark} from './upstream/src/reader/engine'

import {indexWords} from './upstream/shared/mark-index'

type LocalMark=Mark & {alignmentSource?:string}

export function annotations(current:()=>Book, post:(message:object)=>void){
  let saved:LocalMark[]=[]
  // 換章與重畫都要核對。舊字位只用來核對長度，不能直接拿來畫或判斷點擊。
  function paint(){
    const book=current(), text=book.ix?.T??''
    const starts:Record<string,number>=Object.create(null)
    let checking=false
    book.marks=saved.flatMap(m=>{
      if(!m.alignmentSource)return [m]
      if(m.ch!==book.ch)return []
      checking=true
      const words=indexWords(m.quote)
      if(!words || m.start<0 || words.length!==m.end-m.start)return []
      const start=text.indexOf(words)
      if(start<0 || start!==text.lastIndexOf(words))return []
      starts[m.id]=start
      return [{...m,start,end:start+words.length}]
    })
    if(checking)post({alignedChapter:book.ch,starts})
    // 先拿掉舊的再放新的。同一個名字直接換內容，iOS 27 不會重畫，要捲一下才看得到；
    // 只拿掉、不先清空，iOS 26 擦掉後黃色還留著
    for(const name of ['mark','note']){
      CSS.highlights.get(name)?.clear()
      CSS.highlights.delete(name)
    }
    book.paintMarks()
  }
  function selection(){
    const book=current(), range=book?.selectionMark()
    return range?{ch:book.ch,...range}:null
  }
  function markAt(x:number,y:number){
    return current().markAtPoint(x,y)?.id
  }
  document.addEventListener('selectionchange',()=>post({selection:selection()}))
  return {
    selection,markAt,
    paint,
    setMarks(marks:LocalMark[]){
      saved=marks
      paint()
    },
    tap(event:MouseEvent){
      const mark=markAt(event.clientX,event.clientY)
      if(mark)post({mark})
      return !!mark
    }
  }
}

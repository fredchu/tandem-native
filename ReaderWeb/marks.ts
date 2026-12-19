import type {Book, Mark} from './upstream/src/reader/engine'

export function annotations(current:()=>Book, post:(message:object)=>void){
  function selection(){
    const book=current(), range=book?.selectionMark()
    return range?{ch:book.ch,...range}:null
  }
  function markAt(x:number,y:number){
    return current().markAtPoint(x,y)?.id
  }
  // 先拿掉舊的再放新的。同一個名字直接換內容，iOS 27 不會重畫，要捲一下才看得到；
  // 只拿掉、不先清空，iOS 26 擦掉後黃色還留著
  function paint(){
    for(const name of ['mark','note']){
      CSS.highlights.get(name)?.clear()
      CSS.highlights.delete(name)
    }
    current().paintMarks()
  }
  document.addEventListener('selectionchange',()=>post({selection:selection()}))
  return {
    selection,markAt,paint,
    setMarks(marks:Mark[]){
      current().marks=marks
      paint()
    },
    tap(event:MouseEvent){
      const mark=markAt(event.clientX,event.clientY)
      if(mark)post({mark})
      return !!mark
    }
  }
}

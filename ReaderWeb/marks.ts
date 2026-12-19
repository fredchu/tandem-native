import type {Book, Mark} from './upstream/src/reader/engine'

export function annotations(current:()=>Book, post:(message:object)=>void){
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
    setMarks(marks:Mark[]){
      const book=current()
      book.marks=marks
      book.paintMarks()
    },
    tap(event:MouseEvent){
      const mark=markAt(event.clientX,event.clientY)
      if(mark)post({mark})
      return !!mark
    }
  }
}

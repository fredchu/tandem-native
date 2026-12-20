import {pager} from './pager'
import {topOff} from './lead'
import {getS2T,type Book} from './upstream/src/reader/engine'

export function typography(host:HTMLElement,current:()=>Book, jump:(n:number,pos:any)=>Promise<boolean>,
  openAt:(n:number,pos:any)=>Promise<boolean>, loading:()=>boolean,changed:()=>void,
  settled:(root:HTMLElement)=>Promise<unknown>,speaking:()=>number){
  const data=document.body.dataset
  let pages=false, sequence=0
  function apply(options:any={}){
    data.font=options.font??'sans'
    data.align=options.align??'book'
    data.vertical=options.vertical??'book'
    data.bi=options.bilingual??'both'
    pages=options.layout==='pages'
    return JSON.stringify(Object.entries(options).sort()) // App 每次送來的欄位順序不一定一樣
  }
  function flow(vertical:boolean){
    if(data.vertical==='on'||(data.vertical!=='off'&&vertical))return 'vrl'
    return pages&&!current().item.imageBook?'page':'y'
  }
  async function convert(on:boolean){
    const book=current(), mine=++sequence
    const converter=on?await getS2T():null
    // 正在換章就等它開好，不然會把人拉回原來那章
    while(loading()&&host.isConnected&&mine===sequence)await new Promise(done=>setTimeout(done,30))
    if(current()!==book||mine!==sequence)return
    const off=topOff(book)
    book.s2t=converter
    await openAt(book.ch,{ch:book.ch,off})
  }
  const pagesUI=pager(host,current,jump,loading,changed,flow,settled,speaking)
  function tap(event:MouseEvent){
    const book=current()
    if(book.flow==='y')return false
    const x=(event.clientX-host.getBoundingClientRect().left)/host.clientWidth
    if(x>=.3&&x<=.7)return false
    pagesUI.turn((x<.3?-1:1)*(book.flow==='vrl'?-1:1))
    return true
  }
  return {apply,flow,tap,convert,pagesUI}
}

import {Book,getS2T} from './upstream/src/reader/engine'
const host=document.querySelector('main'), root=document.querySelector('article')
let item,book,loading,curSub,anchor,sel,ch,docChars,pins,tabY,cue=-1,flow,bookVertical,canColumns,oneCol,chFrac,overall,totalChars
const native=false,playing=false,mine=false,duration=0,prefs={vertical:'book',layout:'scroll'}
function dropHeld(){}
function updateCurSub(){}
function placeTab(){}
function updateFrac(){chFrac=book.frac}
async function tick(){document.body.dataset.flow=flow}
window.reader={
 async start(value){
  item=value
  totalChars=item.chapters.reduce((s,c)=>s+c.chars,0)
  book=new Book(item,host,root,document.querySelector('#styles'))
  if(item.settings?.s2t??item.simplified)book.s2t=await getS2T()
  await book.loadCues()
  await openAt(0,null)
 },
 selection(){return {ch:book.ch,...book.selectionMark()}},
 sample(f){
  book.frac=f
  updateFrac()
  overall=progress()
  return currentPos()
 }
}
// 缺圖佔位高度必須相同，否則相同比例落在不同的字。
host.addEventListener('error',e=>{if(e.target instanceof HTMLImageElement)e.target.classList.add('broken')},true)

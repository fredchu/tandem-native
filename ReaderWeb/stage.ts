import {Book} from './upstream/src/reader/engine'

// 換章的後台：新的一章先在底下的卡片備好（樣式、字體、圖都到齊），再一次換上去。
export type Slot={n:number,card:HTMLElement,root:HTMLElement,book:Book,ready:boolean,at:string,done:Promise<void>,shown:Promise<void>}  // done＝字排好，shown＝章首與章尾的圖也到了

// 兩章會同時在畫面上，各章的樣式只能管自己那張卡。:where 不增加權重，排版結果跟沒加時相同
function scope(rules:CSSRuleList,part:string){
  for(const rule of rules as any){
    if(rule.selectorText!=null){
      let depth=0,start=0
      const parts:string[]=[],text:string=rule.selectorText
      for(let i=0;i<=text.length;i++){
        if('(['.includes(text[i]??' '))depth++
        else if(')]'.includes(text[i]??' '))depth--
        else if(i===text.length||text[i]===','&&!depth){parts.push(text.slice(start,i));start=i+1}
      }
      rule.selectorText=parts.map(s=>s.replace(/\.bk(?![\w-])/,`.bk:where([data-part="${part}"])`)).join(',')
    }else if(rule.cssRules&&rule.type!==CSSRule.KEYFRAMES_RULE)scope(rule.cssRules,part)
  }
}

export function stage(host:HTMLElement,root:HTMLElement,current:()=>Book,settled:(root:HTMLElement)=>Promise<unknown>,arrived:(slot:Slot)=>void){
  const slots=new Map<number,Slot>()
  let serial=0
  function drop(n:number){
    const slot=slots.get(n)
    slots.delete(n)
    slot?.card.remove()
    slot?.book.styleHost.remove()
  }
  // 滑進來會停在章首或章尾，那兩頁內的圖先載好，其餘接著載
  async function pictures(inner:HTMLElement){
    const all=inner.getBoundingClientRect(),near=host.clientHeight*2
    const held=[...inner.querySelectorAll<HTMLImageElement>('img[data-held]')].map(img=>({img,r:img.getBoundingClientRect()}))
    const edge=held.filter(({r})=>r.top<all.top+near||r.bottom>all.bottom-near)
    for(const {img} of edge)img.loading='eager'
    await Promise.race([Promise.all(edge.map(({img})=>img.decode().catch(()=>{}))),new Promise(done=>setTimeout(done,1000))])
    for(const {img} of held)img.loading='eager'
  }
  function load(n:number){
    const b=current(),old=slots.get(n)
    if(old&&old.book.item===b.item&&old.book.s2t===b.s2t)return old
    drop(n)
    const part=String(++serial)
    const card=document.createElement('div'),inner=document.createElement('article'),styles=document.createElement('div')
    card.className='card under'
    card.setAttribute('aria-hidden','true')
    inner.className='bk'
    inner.dataset.part=part
    card.append(inner)
    card.addEventListener('error',e=>{if(e.target instanceof HTMLImageElement)e.target.classList.add('broken')},true)
    // 樣式檔先載不生效，限定好範圍才打開，不然會閃到目前這一章
    styles.replaceChildren=(...nodes)=>{
      for(const node of nodes)if(node instanceof HTMLLinkElement)node.media='not all'
      HTMLElement.prototype.replaceChildren.apply(styles,nodes)
      for(const style of styles.querySelectorAll('style'))if(style.sheet)scope(style.sheet.cssRules,part)
    }
    host.after(card)
    document.querySelector('#styles')!.after(styles)
    const {mdUrl,docUrl}=b as any
    const book=new Book(b.item,card,inner,styles,mdUrl,docUrl)
    book.s2t=b.s2t
    book.cues=b.cues
    const slot:Slot={n,card,root:inner,book,ready:false,at:'',done:Promise.resolve(),shown:Promise.resolve()}
    slot.done=(async()=>{
      try{
        await book.show(n)
        for(const {sheet} of styles.querySelectorAll('link'))if(sheet){
          try{scope(sheet.cssRules,part)}catch{continue}  // 沒載到的樣式檔不給讀規則，讓它繼續不生效
          sheet.media.mediaText=''  // 改 link 的屬性會重新下載，前面的範圍就白做了
        }
        await settled(inner)
      }catch(error){
        if(slots.get(n)===slot)drop(n)
        throw error
      }
    })()
    slot.shown=slot.done.then(async()=>{
      await new Promise(done=>setTimeout(done))  // 第一次打開會在這時搬走，圖由那邊載
      if(slots.get(n)!==slot)return
      await pictures(inner)
      slot.ready=true
      if(slots.get(n)===slot)arrived(slot)
    })
    slot.shown.catch(()=>{})
    slots.set(n,slot)
    return slot
  }
  // 整章搬進正式的內文卡。節點沒換，圖不重載，文字索引照用
  function adopt(slot:Slot){
    const b=current() as any
    slots.delete(slot.n)
    root.className=slot.root.className
    root.dataset.part=slot.root.dataset.part
    const all=document.createDocumentFragment()
    while(slot.root.firstChild)all.append(slot.root.firstChild)
    root.replaceChildren(all)
    document.querySelector('#styles')!.remove()
    slot.book.styleHost.id='styles'
    for(const key of ['styleHost','ch','ix','aix','spans','cueFrom','cueTo','alignRate'] as const)b[key]=slot.book[key]
    slot.card.remove()
  }
  return {
    load,adopt,
    // 只留前後一章
    trim(){for(const n of [...slots.keys()])if(Math.abs(n-current().ch)!==1)drop(n)},
    clear(){for(const n of [...slots.keys()])drop(n)},
    stale(){for(const slot of slots.values())slot.at=''},
  }
}

import {createServer} from 'node:http'
const scenes=JSON.parse(process.env.SCENES)
const history=new Map()
const items=Array.from({length:Number(process.env.COUNT||36)},(_,i)=>{
  const kind=i<5?'epub':i===5?'audio':'md'
  const id=(i+1).toString(16).padStart(16,'0')
  const source=['書庫','書庫','對照版','Podcast','損壞範例','逐字稿'][i]||'晨間隨筆'+(i>10?'':i)
  return {id,no:i+1,kind,title:scenes[i%3][0]+'・'+(i+1),author:'小林',source,
    chapters:kind==='epub'?3:1,added:Date.now()-86400000*i,
    simplified:i===6,bilingual:i===2,lang:'zh',book:kind==='epub',category:null,cover:[0,5].includes(i),coverUrl:[0,5].includes(i)?'/api/cover/'+id:null,
    published:null,pubSort:null,rating:null,audio:[0,5].includes(i)?{id:i===0?'paired':id,duration:60}:null}
})
function doc(item,n){
  const lines=scenes[n%3][1]
  let html=Array.from({length:100},(_,i)=>'<p>'+i+' '+(item.simplified?'这里的蓝色花园。':lines[i%10])+'</p>'+(item.bilingual?'<p lang="en">Morning at the harbour.</p>':'')).join('')
  if(item.no===8) html+='<img src="https://example.invalid/test.png">'
  if(item.no===9) html+='<img src="/api/img/example.svg">'
  return {html,inline:item.no===2?'.bk { writing-mode: vertical-rl }':'',styles:[],bodyClass:''}
}
if(process.argv.includes('--check')){
  const counts={總數:items.length}
  for(const [key,test] of Object.entries({md:x=>x.kind==='md',epub:x=>x.kind==='epub',直排:x=>doc(x,0).inline,配對:x=>x.audio&&x.kind==='epub',audio:x=>x.kind==='audio',簡體:x=>x.simplified,雙語:x=>x.bilingual,外站圖:x=>doc(x,0).html.includes('https://'),壞檔:x=>x.no===5}))
    counts[key]=items.filter(test).length
  console.log(counts)
  process.exit(items.length>=30&&Object.values(counts).every(Boolean)?0:1)
}
createServer(async(req,res)=>{
  const [, ,route,id,n]=req.url.split('?')[0].split('/')
  const send=(body,status=200,type='application/json')=>{
    const data=type==='application/json'?JSON.stringify(body):body
    res.writeHead(status,{'Content-Type':type,'Content-Length':Buffer.byteLength(data)}).end(data)
  }
  const latest=x=>history.get(x)?.[0]??null
  const fault=process.env.FAULT
  // odd：伺服器照收照存的怪資料。小數時間、超大數、空值、缺欄位，整項壞掉的夾在中間。
  const strange=x=>fault!=='odd'?undefined:({7:{ch:0,all:0.3,at:x.added+0.5},8:{ch:0,all:0.4,at:1e300},9:{ch:0,all:null,at:null},10:{ch:1.5,off:2.5,all:7,at:x.added+0.25},11:{all:0.5,at:x.added+0.75}})[x.no]
  if(fault==='disconnect')return res.destroy()
  if(['401','403','400','404'].includes(fault)&&route==='progress')return send({},Number(fault))
  if(route==='library') return send({now:Date.now(),scan:{running:false},items:items.slice(0,fault==='empty'?0:fault==='shrink'?12:items.length).map(x=>{
    const p=latest(x.id)??strange(x)
    return {...x,progress:p&&{ch:p.ch,all:p.all,at:p.at}}
  }).flatMap(x=>fault!=='odd'?[x]:x.no===12?[{...x,added:null,author:null,published:{date:5},pubSort:7,chapters:'一'},{id:'broken-item',kind:'未來的種類'},null,{title:'沒有代號'}]:[x])})
  if(route==='item'&&id==='paired')return send({redirect:items[0].id})
  if(route==='settings')return send({})
  if(route==='css')return send('.bk { color: inherit }',200,'text/css')
  if(['img','cover','file'].includes(route))return send('<svg xmlns="http://www.w3.org/2000/svg" width="80" height="80"><circle cx="40" cy="40" r="35"/></svg>',200,'image/svg+xml')
  const x=items.find(i=>i.id===id)
  if(!x)return send({},404)
  switch(route){
    case 'item':return send({...x,cover:x.coverUrl,realKind:x.kind,lang:'zh',progress:latest(id)??strange(x)??null,settings:fault==='odd'?[]:{},movedFrom:[],
      audio:x.audio&&{...x.audio,vtt:'/api/vtt/'+id,url:'/api/audio/'+x.audio.id+'.m4a?v=1-1',cover:x.coverUrl,title:x.title,lang:'zh',cues:10,cueMap:x.kind==='epub'?[[0,3],[3,6],[6,10]]:null},
      chapters:scenes.slice(0,x.chapters).map(([title])=>({title,chars:2000}))})
    case 'doc':case 'md':return x.no===5?send({},422):send(doc(x,Number(n||0)))
    case 'vtt':return send('WEBVTT\n\n'+scenes[0][1].map((s,i)=>'00:00:'+String(i*5).padStart(2,'0')+'.000 --> 00:00:'+String(i*5+5).padStart(2,'0')+'.000\n'+s).join('\n\n'),'200','text/vtt')
    case 'marks':return send([])
    case 'progress':
      if(req.method==='PUT'){
        let body=''
        for await(const chunk of req)body+=chunk
        try{
          const p=JSON.parse(body)
          if(!Number.isFinite(p.at))return send({},400)
          const now=latest(id)??strange(x)
          if(now?.at>p.at)return send(now,409)
          if(fault==='race')history.set(id,[{ch:0,off:57,all:0.3,at:p.at-1}])
          history.set(id,[p,...history.get(id)||[]].slice(0,10))
          return send({ok:true})
        }catch{return send({},400)}
      }
      return send(n==='history'?[...history.get(id)||[],...strange(x)?[null,strange(x),{}]:[]]:latest(id)||strange(x)||{})
    default:return send({},404)
  }
}).listen(Number(process.env.PORT||18768),'127.0.0.1',()=>console.log('示範伺服器已啟動',process.env.PORT||18768))

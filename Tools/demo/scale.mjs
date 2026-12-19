// 把示範書庫放大成 COUNT 項（預設 1605），內容照舊來自示範伺服器，進度自己記。
// /ctl/cut?after=N：再回 N 個請求就斷線，斷著直到 /ctl/open；/ctl/log：請求數與收到的寫入；/ctl/slow?ms=N：每個請求多等。
import {createServer} from 'node:http'
const [port,upstream,count]=[['PORT',18787],['UPSTREAM',18773],['COUNT',1605]].map(([k,v])=>Number(process.env[k]??v))
const base=(await (await fetch(`http://127.0.0.1:${upstream}/api/library`)).json()).items
const sources=['晨讀','港邊週報','燈塔筆記','市集日誌','山路來信']
const items=Array.from({length:count},(_,k)=>{
  const from=base[k%base.length]
  const source=from.kind==='md'?sources[k<900?0:k%sources.length]:from.source
  return {...from,id:from.id+'-'+k,no:k+1,title:from.title+' '+k,source,added:Date.now()-60000*k,progress:null}
})
const history=new Map(),cache=new Map(),puts=[]
let left=Infinity,slow=0,total=0
async function origin(path){
  if(!cache.has(path)){
    const r=await fetch(`http://127.0.0.1:${upstream}${path}`)
    cache.set(path,{status:r.status,type:r.headers.get('content-type')??'application/json',body:Buffer.from(await r.arrayBuffer())})
  }
  return cache.get(path)
}
createServer(async(req,res)=>{
  const url=new URL(req.url,'http://x'),[,area,route,id='',more]=url.pathname.split('/')
  const send=(body,status=200)=>{
    const data=Buffer.from(JSON.stringify(body))
    res.writeHead(status,{'Content-Type':'application/json','Content-Length':data.length}).end(data)
  }
  if(area==='ctl'){
    if(route==='cut')left=Number(url.searchParams.get('after')??0)
    if(route==='open')left=Infinity
    if(route==='slow')slow=Number(url.searchParams.get('ms')??0)
    return send({total,puts,cut:left<=0})
  }
  if(left<=0)return res.destroy()
  left--
  total++
  if(slow)await new Promise(done=>setTimeout(done,slow))
  const latest=history.get(id)?.[0]??null
  if(route==='library')return send({now:Date.now(),scan:{running:false},items:items.map(x=>{
    const p=history.get(x.id)?.[0]
    return p?{...x,progress:{ch:p.ch,all:p.all,at:p.at}}:x
  })})
  if(route==='progress'){
    if(req.method!=='PUT')return send(more==='history'?history.get(id)??[]:latest??{})
    let body=''
    for await(const part of req)body+=part
    const p=JSON.parse(body)
    if(latest?.at>p.at)return send(latest,409)
    puts.push({id,...p})
    history.set(id,[p,...history.get(id)??[]].slice(0,10))
    return send({ok:true})
  }
  const cut=id.lastIndexOf('-'),real=cut>0&&['item','doc','md','marks'].includes(route)?id.slice(0,cut):id
  const got=await origin(url.pathname.replace('/'+id,'/'+real)+url.search)
  if(res.destroyed)return
  if(route==='item'&&got.status===200)return send({...JSON.parse(got.body),id,progress:latest})
  res.writeHead(got.status,{'Content-Type':got.type,'Content-Length':got.body.length}).end(got.body)
}).listen(port,'127.0.0.1',()=>console.log('放大版示範書庫',{port,count,upstream}))

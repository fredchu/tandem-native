// 轉給示範伺服器，音檔慢慢送。CUT 次以內的音檔請求送到一半就斷線；TAG=1 時附上 ETag，系統才可能接著抓。只給本機測試用。
import {createServer,request} from 'node:http'
const [port,upstream,tag,pause]=['PORT','UPSTREAM','TAG','PAUSE'].map((k,i)=>Number(process.env[k]??[18775,18774,0,100][i]))
let left=Number(process.env.CUT??1)
createServer((req,res)=>{
  const up=request({host:'127.0.0.1',port:upstream,path:req.url,method:req.method,headers:req.headers},async r=>{
    if(!req.url.startsWith('/api/audio/')){res.writeHead(r.statusCode,r.headers);return void r.pipe(res)}
    const size=Number(r.headers['content-length']),cut=left-->0
    console.log('音檔',r.statusCode,'範圍',req.headers.range??'無','長度',size,cut?'送一半就斷':'送完')
    res.writeHead(r.statusCode,tag?{...r.headers,etag:'"demo"'}:r.headers)
    let sent=0
    for await(const part of r){
      if(res.destroyed)return console.log('對方先離開，已送',sent)
      res.write(part)
      sent+=part.length
      if(cut&&sent>=size/2)return void setTimeout(()=>res.destroy(),200)
      await new Promise(done=>setTimeout(done,pause))
    }
    res.end()
  })
  up.on('error',()=>res.destroy())
  req.pipe(up)
}).listen(port,'127.0.0.1',()=>console.log('切線代理',{port,upstream,tag,left}))

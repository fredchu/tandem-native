// 轉給示範伺服器，每個請求多等 DELAY 毫秒；IMAGES 大於 0 時，每篇 md 多塞幾張 266KB 的假圖。只給本機量時間用。
import {createServer,request} from 'node:http'
const [port,upstream,delay,images]=['PORT','UPSTREAM','DELAY','IMAGES'].map((k,i)=>Number(process.env[k]??[18774,18773,100,25][i]))
const picture=Buffer.alloc(266000,1)
let active=0,peak=0
createServer((req,res)=>{
  active++
  peak=Math.max(peak,active)
  res.on('close',()=>active--)
  setTimeout(()=>{
    if(req.url==='/peak'){res.end(String(peak));peak=0;return}
    if(req.url.startsWith('/api/img/delay-'))return res.writeHead(200,{'Content-Type':'image/png'}).end(picture)
    const up=request({host:'127.0.0.1',port:upstream,path:req.url,method:req.method,headers:req.headers},async r=>{
      const parts=[]
      for await(const c of r)parts.push(c)
      let body=Buffer.concat(parts)
      const md=req.url.match(/^\/api\/md\/(\w+)/)
      if(md&&images&&r.statusCode===200){
        const doc=JSON.parse(body)
        doc.html+=Array.from({length:images},(_,i)=>`<img src="/api/img/delay-${md[1]}-${i}.png">`).join('')
        body=Buffer.from(JSON.stringify(doc))
      }
      res.writeHead(r.statusCode,{'Content-Type':r.headers['content-type']??'application/json','Content-Length':body.length}).end(body)
    })
    up.on('error',()=>res.destroy())
    req.pipe(up)
  },delay)
}).listen(port,'127.0.0.1',()=>console.log('延遲代理',{port,upstream,delay,images}))

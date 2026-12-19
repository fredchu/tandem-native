// 給 OfflineKillTests 用：擋在示範伺服器前面，可以斷線、恢復，也可以當場強制結束指定模擬器裡的 App。
// UPSTREAM=18890 PORT=18891 DEVICE=<模擬器代號> node AppUITests/gate.mjs
// /ctl/cut 斷線，/ctl/open 恢復，/ctl/kill 強制結束並回報結束了幾個
import {createServer, request} from 'node:http'
import {execFileSync} from 'node:child_process'
const port=Number(process.env.PORT||18891), upstream=Number(process.env.UPSTREAM||18890), device=process.env.DEVICE
if(!/^[0-9A-F-]{36}$/.test(device||'')) throw Error('要給模擬器代號')
let cut=false, writes=0
function kill(){
  let found=[]
  try{found=execFileSync('pgrep',['-f',`Devices/${device}/.*TandemNative\\.app/TandemNative( |$)`]).toString().trim().split('\n').map(Number)}catch{}
  for(const pid of found) process.kill(pid,'SIGKILL')
  return found.length
}
createServer((req,res)=>{
  if(req.url.startsWith('/ctl/')){
    if(req.headers['sec-fetch-site']) return res.writeHead(403).end() // 瀏覽器開的網頁不可以叫它斷線或結束 App
    const what=req.url.slice(5); let killed=0
    if(what==='cut') cut=true
    if(what==='open') cut=false
    if(what==='kill') killed=kill()
    return res.writeHead(200,{'Content-Type':'application/json'}).end(JSON.stringify({cut,killed,writes}))
  }
  if(cut) return res.destroy()
  if(req.method!=='GET') writes++
  const out=request({host:'127.0.0.1',port:upstream,path:req.url,method:req.method,headers:req.headers},reply=>{
    res.writeHead(reply.statusCode,reply.headers); reply.pipe(res)
  })
  out.on('error',()=>res.destroy()); req.pipe(out)
}).listen(port,'127.0.0.1') // 只收本機連線

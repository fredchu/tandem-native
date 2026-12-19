import {createServer, request} from 'node:http'
import {request as secure} from 'node:https'
import {pathToFileURL} from 'node:url'

export function proxy(upstream) {
  const origin = new URL(upstream).origin
  return createServer((req,res)=>{
    if(req.method !== 'GET'){
      console.warn('拒絕',req.method)
      return res.writeHead(405,{Allow:'GET'}).end()
    }
    const target=new URL(origin+req.url)
    if(!req.url.startsWith('/api/') || target.origin!==origin || !target.pathname.startsWith('/api/'))
      return res.writeHead(403).end()
    const out=(target.protocol==='https:'?secure:request)(target,reply=>{
      if(reply.statusCode>=300 && reply.statusCode<400){
        reply.resume()
        return res.writeHead(502).end()
      }
      res.writeHead(reply.statusCode,{'Content-Type':reply.headers['content-type']||'application/octet-stream'})
      reply.on('error',()=>res.destroy()).pipe(res)
    })
    out.on('error',()=>res.headersSent?res.destroy():res.writeHead(502).end()).end()
  })
}
if(import.meta.url===pathToFileURL(process.argv[1]).href)
  proxy(process.env.UPSTREAM).listen(Number(process.env.PORT||18769),'127.0.0.1')

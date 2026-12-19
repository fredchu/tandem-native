import {fileURLToPath} from 'node:url'
import {test} from 'node:test'
import assert from 'node:assert/strict'
import {createServer} from 'node:http'
import {execFileSync} from 'node:child_process'
test('拒絕寫入和 HEAD，只有 GET 能到上游', async t=>{
 const {proxy}=await import('./readonly-proxy.mjs')
 let hits=0
 const listen=s=>new Promise(resolve=>s.listen(0,'127.0.0.1',()=>{
   t.after(()=>s.close());resolve('http://127.0.0.1:'+s.address().port)
 }))
 const url=await listen(proxy(await listen(createServer((req,res)=>{hits++;res.end(req.url)}))))
 for(const method of ['PUT','HEAD']) assert.equal((await fetch(url+'/api/progress/x',{method})).status,405)
 assert.equal(hits,0)
 assert.equal(await (await fetch(url+'/api/library')).text(),'/api/library')
 assert.equal(hits,1)
})
test('示範庫種類齊全',()=>assert.match(execFileSync(fileURLToPath(new URL('./demo/run.sh',import.meta.url)),['--check']).toString(),/直排/))

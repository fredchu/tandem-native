import {spawn} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {setTimeout as sleep} from 'node:timers/promises'
const port=Number(process.env.CHECK_PORT||18772)
const base='http://127.0.0.1:'+port
const child=spawn(fileURLToPath(new URL('run.sh',import.meta.url)),[],{env:{...process.env,PORT:String(port)},stdio:['ignore','ignore','inherit']})
try {
  let checked=false
  for(let i=0;i<240;i++){
    if(child.exitCode!==null) throw Error('啟動失敗')
    await sleep(500)
    const lib=await fetch(base+'/api/library').then(r=>r.json()).catch(()=>null)
    if(!lib || lib.scan.running || lib.items.length<30) continue
    const items=lib.items
    const count=test=>items.filter(test).length
    const counts={總數:items.length,md:count(x=>x.kind==='md'),epub:count(x=>x.kind==='epub'),
      直排:count(x=>x.title.includes('論語')),配對:count(x=>x.audio&&x.kind==='epub'),
      audio:count(x=>x.kind==='audio'),簡體:count(x=>x.simplified),雙語:count(x=>x.bilingual),外站圖:0}
    for(const item of items.filter(x=>x.kind==='md')){
      if((await (await fetch(base+'/api/md/'+item.id)).text()).includes('example.invalid')) { counts.外站圖++; break }
    }
    console.log(counts)
    if(!Object.values(counts).every(Boolean)) throw Error('缺少示範種類')
    checked=true
    break
  }
  if(!checked) throw Error("示範書庫無法讀取")
} finally { child.kill() }

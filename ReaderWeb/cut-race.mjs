// 翻頁途中圖到了：掃過各種時間差，看下一頁有沒有接著上一頁的最後一行。幾個版本輪流量，條件相同
// node cut-race.mjs 名字=<Reader 資料夾/> [名字=<Reader 資料夾/>…]
import {slowBook,cuts,lines,linesThenTap,stopped} from './cut.mjs'
const builds=process.argv.slice(2).map(s=>s.split('='))
const all=Object.fromEntries(builds.map(([name])=>[name,{flips:0,skip:0,again:0,stuck:0,cut:0,unread:0,slow:0}]))
for(const kinds of [['lost'],['pair'],['unknown'],['lost','wide','pair','unknown','tall']]){
  for(let n=0;n<32;n++)for(const [name,assets] of n%2?[...builds].reverse():builds){
    const wait=300+n*85,after=[],sum=all[name]
    const p=await slowBook({after:f=>after.push(f)},assets,{wait,kinds})
    for(let i=1;i<=7;i++){
      const a=await linesThenTap(p,360)
      await p.waitForTimeout(260)
      if(await stopped(p))sum.slow++  // 260 毫秒時還在動：太早量會誤判成停在原頁
      const b=await lines(p)
      sum.flips++
      if((await cuts(p)).includes('切到')){
        await p.waitForTimeout(150)
        const still=await cuts(p)
        if(still.includes('切到')){sum.cut++;console.log(name,'切行留著',kinds.join(),wait,'第',i,'次',still)}
      }
      if(a.last==null||b.first==null){sum.unread++;continue}
      const gap=b.first-a.last
      if(gap===1)continue
      const what=b.first===a.first?'stuck':gap>1?'skip':'again'
      sum[what]++
      console.log(name,{stuck:'停在原頁',skip:'漏',again:'重複'}[what],kinds.join(),wait,'第',i,'次',JSON.stringify({a,b}))
    }
    await after[0]()
  }
}
for(const [name,s] of Object.entries(all))console.log('合計',name,`翻頁 ${s.flips}、漏字 ${s.skip}、重複 ${s.again}、停在原頁 ${s.stuck}、切行留著 ${s.cut}、整頁是圖量不到 ${s.unread}、260 毫秒還沒停 ${s.slow}`)

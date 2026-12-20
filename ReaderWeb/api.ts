// 沒有本文的章：給一頁說明，不連網
export const missing='missing'
// 尚未回覆的本機請求要留到完成。否則 WebKit 可能提前回收等待中的
// Promise，讓 reader.start 的回呼失效，原生端等不到原定的逾時重試。
const pending=new Set<Promise<Response>>()
// 這一章的圖多寬多高，原生端先讀好跟內文一起給。鍵是 img 的 src
export const sizes:Record<string,[number,number]>={}
export async function getJson(path:string){
  if(path===missing)return {html:'<p>這一章的內容打不開。</p>',styles:[],inline:'',bodyClass:''}
  const request=fetch(path)
  pending.add(request)
  const response=await request.finally(()=>pending.delete(request))
  if(!response.ok)throw Object.assign(Error('讀不到本機內容'),{status:response.status})
  const doc=await response.json()
  Object.assign(sizes,doc.sizes)  // 鄰章預覽也走這裡，所以累加，不整份換掉
  return doc
}

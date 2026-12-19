// 沒有本文的章：給一頁說明，不連網
export const missing='missing'
export async function getJson(path:string){
  if(path===missing)return {html:'<p>這一章的內容打不開。</p>',styles:[],inline:'',bodyClass:''}
  const response=await fetch(path)
  if(!response.ok)throw Object.assign(Error('讀不到本機內容'),{status:response.status})
  return response.json()
}

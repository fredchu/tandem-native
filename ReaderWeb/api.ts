export async function getJson(path:string){
  const response=await fetch(path)
  if(!response.ok)throw Object.assign(Error('讀不到本機內容'),{status:response.status})
  return response.json()
}

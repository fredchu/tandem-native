export async function getJson(path:string){
  const response=await fetch(path)
  if(!response.ok)throw Error('讀不到本機內容')
  return response.json()
}

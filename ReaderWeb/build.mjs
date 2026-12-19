import {build} from 'esbuild'
import {execFileSync} from 'node:child_process'
import {mkdirSync,writeFileSync,readFileSync,copyFileSync} from 'node:fs'
const out='../Packages/TandemKit/Sources/TandemKit/Reader/'
mkdirSync(out,{recursive:true})
mkdirSync('../build',{recursive:true})
const original=path=>execFileSync('git',['-C',process.env.HOME+'/dev/tandem-reader','show','26ebde4:'+path],{encoding:'utf8'}).split('\n')
const reader=original('src/routes/Reader.svelte')
const lines=(a,b)=>reader.slice(a-1,b).join('\n')
const css=[original('src/app.css').slice(13,106).join('\n'),lines(1844,1857),lines(1864,1923),lines(2517,2530),lines(2553,2560),lines(2562,2637)].join('\n')
writeFileSync(out+'reader.css',css.replace(/:global\(([^\n]+?)\)(?=\s*[,\{]|\s+\.bk|\s+\.deckapp)/g,'$1')+'\n'+readFileSync('host.css','utf8'))
// 字體檔跟網頁版同一份。拿掉 local()，模擬器和真機才走同一條路
let faces=''
for(const [name,license] of [['noto-serif-tc','OFL.txt'],['lxgw-wenkai-tc','OFL-LXGW.txt']]){
  const from=path=>execFileSync('git',['-C',process.env.HOME+'/dev/tandem-reader','show','26ebde4:src/fonts/'+path],{maxBuffer:1e7})
  const sheet=from(name+'.css').toString().replace(/local\([^)]*\),/g,'')
  mkdirSync(out+'fonts/'+name,{recursive:true})
  for(const [,file] of sheet.matchAll(/url\('\.\/([^']+)'\)/g))writeFileSync(out+'fonts/'+file,from(file))
  writeFileSync(out+'fonts/'+license,from(license))
  faces+=sheet.slice(sheet.indexOf('@font-face'))
}
writeFileSync(out+'fonts/fonts.css',faces)
copyFileSync('index.html',out+'index.html')
for(const f of ['LICENSE','THIRD_PARTY_LICENSES.md'])copyFileSync('node_modules/opencc-js/'+f,out+'OpenCC-'+f)
const options={bundle:true,minify:true,plugins:[{name:'local',setup(b){
  b.onResolve({filter:/lib\/api$/},()=>({path:process.cwd()+'/api.ts'}))
}}]}
await build({...options,entryPoints:['reader-host.ts'],outfile:out+'reader.js'})
const reference=readFileSync('reference.ts','utf8')+'\n'+lines(358,390)+'\n'+lines(393,412)+'\n'+lines(481,498)+'\nfunction progress(){\n'+lines(167,172)+'\n}'
await build({...options,stdin:{contents:reference,loader:'ts',resolveDir:process.cwd()},outfile:'../build/reference.js'})

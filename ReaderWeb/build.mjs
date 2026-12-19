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
copyFileSync('index.html',out+'index.html')
for(const f of ['LICENSE','THIRD_PARTY_LICENSES.md'])copyFileSync('node_modules/opencc-js/'+f,out+'OpenCC-'+f)
const options={bundle:true,minify:true,plugins:[{name:'local',setup(b){
  b.onResolve({filter:/lib\/api$/},()=>({path:process.cwd()+'/api.ts'}))
}}]}
await build({...options,entryPoints:['reader-host.ts'],outfile:out+'reader.js'})
const reference=readFileSync('reference.ts','utf8')+'\n'+lines(358,390)+'\n'+lines(393,412)+'\n'+lines(481,498)+'\nfunction progress(){\n'+lines(167,172)+'\n}'
await build({...options,stdin:{contents:reference,loader:'ts',resolveDir:process.cwd()},outfile:'../build/reference.js'})

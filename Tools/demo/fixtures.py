"""只在工作樹的 build 下執行既有示範產生器。"""
import json
import os
from pathlib import Path
import runpy
import shutil

root = Path.cwd()
tools = Path.home() / 'dev/tandem-reader-ios/Tools/demo-server'
source = Path.home() / 'dev/tandem-reader'
shutil.copyfile(tools / 'generate.py', root / 'generate.py')
demo = runpy.run_path(str(root / 'generate.py'))
books = root / '.data/books'
books.mkdir(parents=True, exist_ok=True)
for key in ('paired','second','audio'):
    for ext in ('epub','json','m4a','png','vtt'):
        fixture = tools / '.data/books' / (key+'.'+ext)
        if fixture.exists():
            shutil.copyfile(fixture, books / fixture.name)
if all((books / (key+'.m4a')).exists() for key in ('paired','second','audio')):
    (books / 'text.md').write_text('# 巷口的書店\n\n' + '窗邊有一本打開的書。' * 100)
if not (books / 'text.md').exists():
    demo['generate']()
shutil.copyfile(source / 'test/fixtures/lunyu-vertical.epub', books / 'vertical.epub')
lines = ['<span class="src">Morning</span></p><p class="tgt-zh">清晨的河岸，鳥兒從對岸飛過。'] * 100
demo['epub'](books / 'two.epub', '雙語晨讀', [('河岸', lines)])
pod = root / 'podcast'
pod.mkdir(exist_ok=True)
demo['epub'](pod / 'episode.epub', '清晨節目', demo['SCENES'])
for i in range(int(os.environ.get('COUNT',30))):
    body = ('这个星期我们来这里读书，看到许多蓝色的鸟儿飞过树林。' if i == 0 else '雨後的山路，石階旁有一株剛發芽的小樹。')
    text = f'# 清晨散步 {i}\n\n' + (body+'\n\n') * 100
    if i == 1:
        text += '![外站](https://example.invalid/test.jpg)\n'
    (books / f'article{i}.md').write_text(text)
sources = [dict(type=t,path=str(books),label=label) for t,label in [('epub','書庫'),('md','晨讀'),('audio','朗讀')]]
sources.append(dict(type='epub',path=str(pod),label='Podcast'))
(root / 'demo.yaml').write_text(json.dumps(dict(sources=sources),ensure_ascii=False))

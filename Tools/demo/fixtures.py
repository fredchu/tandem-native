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
def png(path, color):
    """一張 120×180 純色圖，下面一條深色帶，當來源標誌"""
    import struct, zlib
    w, h = 120, 180
    raw = b''.join(b'\0' + bytes((30, 30, 30) if 126 < y < 144 else color) * w for y in range(h))
    chunk = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))
logo = root / 'logo.png'
png(logo, (60, 110, 190))
for i in range(int(os.environ.get('COUNT',30))):
    body = ('这个星期我们来这里读书，看到许多蓝色的鸟儿飞过树林。' if i == 0 else '雨後的山路，石階旁有一株剛發芽的小樹。')
    # 第 10 篇起有作者、共用一張來源標誌；前面的沒有作者、沒有封面
    text = ('---\nauthor: 晨間電子報\n---\n' if i >= 10 else '') + f'# 清晨散步 {i}\n\n' + (body+'\n\n') * 100
    if i == 1:
        text += '![外站](https://example.invalid/test.jpg)\n'
    (books / f'article{i}.md').write_text(text)
# GAPS=1：書裡指到不存在的檔，一本缺一種。
if os.environ.get('GAPS'):
    from zipfile import ZipFile
    gaps = root / 'gaps'
    gaps.mkdir(exist_ok=True)
    for kind in ('字型', '樣式', '圖片', '書封', '章節'):
        plain = root / 'plain.epub'
        demo['epub'](plain, '缺' + kind, demo['SCENES'])
        with ZipFile(plain) as old, ZipFile(gaps / (kind + '.epub'), 'w') as new:
            for info in old.infolist():
                text = old.read(info).decode()
                if kind == '章節' and info.filename == 'c1.xhtml':
                    continue
                if kind == '字型':
                    text = text.replace('</head>', '<style>@font-face{font-family:x;src:url(gone.ttf)} p{font-family:x}</style></head>')
                if kind == '樣式':
                    text = text.replace('</head>', '<link rel="stylesheet" href="gone.css"/></head>')
                if kind == '圖片':
                    text = text.replace('<body>', '<body><img src="gone.png"/>')
                if kind == '書封':
                    text = text.replace('</metadata>', '<meta name="cover" content="cov"/></metadata>').replace('<manifest>', '<manifest><item id="cov" href="gone.jpg" media-type="image/jpeg" properties="cover-image"/>')
                new.writestr(info, text.encode())
sources = [dict(type=t,path=str(books),label=label) for t,label in [('epub','書庫'),('md','晨讀'),('audio','朗讀')]]
sources.append(dict(type='epub',path=str(pod),label='Podcast'))
if os.environ.get('GAPS'):
    sources.append(dict(type='epub',path=str(root / 'gaps'),label='缺檔'))
(root / 'demo.yaml').write_text(json.dumps(dict(sources=sources, sourceCovers={'晨間電子報': str(logo)}),ensure_ascii=False))

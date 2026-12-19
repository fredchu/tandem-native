原始碼來自 tandem-reader 的 26ebde4，upstream 下的 engine.ts、textindex.ts、shared/ 保持原樣。打包時只替換 getJson 的匯入位置。樣式與對照函式由 build.mjs 讀同一版 Reader.svelte 和 app.css。簡轉繁使用 opencc-js，授權隨資源附上。明體（Noto Serif TC）與楷體（LXGW WenKai TC）的字體檔、樣式和授權也由 build.mjs 從同一版 src/fonts 取出，只拿掉 local()。

先執行 npm ci 與 npm run build。啟動 ../Tools/demo/run.sh 後執行 npm test，非預設埠以 PORT 指定。對照版直接使用原元件函式，省略播放與 UI 副作用。

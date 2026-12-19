#!/bin/sh
# 真實規模的斷線與強制結束。用法：scale.sh 結果資料夾（要是新的） [kill：只做強制結束]。先開 run.sh（18773）與 scale.mjs（18787）。
out=$1; mkdir -p "$out"; out=$(cd "$out" && pwd); home=http://127.0.0.1:18787
export TANDEM_SCALE_PORT=18787
cd "$(dirname "$0")/../.."
role(){ # 角色 書庫資料夾 紀錄檔
  TANDEM_SCALE_ROLE=$1 TANDEM_SCALE_ROOT=$2 swift test --skip-build --package-path Packages/TandemKit --scratch-path build/swift --filter ScaleTests > "$3" 2>&1
  grep -E "規模｜|✘" "$3" | cut -c1-400
}
ctl(){ curl -s "$home/ctl/$1" > /dev/null; }
now(){ python3 -c 'import time;print(int(time.time()*1000))'; }
swift build --build-tests --package-path Packages/TandemKit --scratch-path build/swift > "$out/build.log" 2>&1 || exit 1
ctl open; ctl "slow?ms=3"
before=$(curl -s $home/ctl/log | python3 -c 'import json,sys;print(json.load(sys.stdin)["total"])')
start=$(now); echo "== 完整同步一次，當作基準"; role sync "$out/full" "$out/full.log"; took=$(($(now) - start))
need=$(($(curl -s $home/ctl/log | python3 -c 'import json,sys;print(json.load(sys.stdin)["total"])') - before))
role check "$out/full" "$out/full-check.log"; echo "全部要 $need 個請求，$took 毫秒"

if [ "$2" != kill ]; then
echo "== 同步到一半斷線，10 次，每次都從空的開始"
for n in 1 2 3 4 5 6 7 8 9 10; do
  echo "第 $n 次，回 $((need * n / 11)) 個請求後斷"
  ctl "cut?after=$((need * n / 11))"; role sync "$out/cut$n" "$out/cut$n.log"; role check "$out/cut$n" "$out/cut$n-a.log"
  ctl open; role sync "$out/cut$n" "$out/cut$n-again.log"; role check "$out/cut$n" "$out/cut$n-b.log"
done
fi
echo "== 同步到一半強制結束，10 次，每次都從空的開始"
for n in 1 2 3 4 5 6 7 8 9 10; do
  role sync "$out/kill$n" "$out/kill$n.log" > /dev/null & job=$!
  while [ ! -s "$out/kill$n.pid" ]; do sleep 0.05; done
  wait_ms=$((took * n / 20)); sleep "$(awk "BEGIN{print $wait_ms/1000}")"
  kill -9 "$(cat "$out/kill$n.pid")" && echo "第 $n 次，開始後 $wait_ms 毫秒強制結束"
  wait $job 2>/dev/null
  grep "同步結束" "$out/kill$n.log" && echo "這次沒打中，不算"
  role check "$out/kill$n" "$out/kill$n-a.log"; role sync "$out/kill$n" "$out/kill$n-again.log"; role check "$out/kill$n" "$out/kill$n-b.log"
done
ctl "slow?ms=0"

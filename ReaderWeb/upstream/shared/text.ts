// 伺服器與瀏覽器共用的文字規則。兩邊算法一樣，位置才對得上。

export type Cue = { start: number; end: number; text: string }

export const isWord = (ch: string) => /[\p{L}\p{N}]/u.test(ch)

// 正規化：只留字母、文字、數字，轉小寫
export function norm(s: string) {
  let out = ''
  for (const ch of s) if (isWord(ch)) out += ch.toLowerCase()
  return out
}

export function parseVtt(txt: string): Cue[] {
  const out: Cue[] = []
  const toSec = (s: string) => {
    const p = s.split(':')
    const [h, m, r] = p.length === 3 ? p : ['0', ...p]
    return +h * 3600 + +m * 60 + parseFloat(r.replace(',', '.'))
  }
  for (const block of txt.replace(/\r/g, '').split(/\n\s*\n/)) {
    const m = block.match(/((?:\d+:)?\d+:\d+[.,]\d+)\s*-->\s*((?:\d+:)?\d+:\d+[.,]\d+)[^\n]*\n([\s\S]+)/)
    if (m) out.push({ start: toSec(m[1]), end: toSec(m[2]), text: m[3].trim() })
  }
  return out
}

// 顯示用標題：拿掉合成引擎字尾等雜訊
export function cleanTitle(t: string) {
  return t
    .replace(/\s*(CosyVoice|CozyVoice|cosyvoice)\s*$/i, '')
    .replace(/\s*[|｜]\s*Pentimetrics\s*:\s*The Trace\s*$/i, '')
    .trim()
}

// 配對用標題：只比字和數字
export function titleKey(t: string) {
  return norm(cleanTitle(t))
}

export function cjkRatio(s: string) {
  let c = 0
  let w = 0
  for (const ch of s) {
    if (!isWord(ch)) continue
    w++
    if (/[㐀-鿿豈-﫿]/.test(ch)) c++
  }
  return w ? c / w : 0
}

// 粗對齊：每段聲音落在哪一章（純文字比對）。回傳每章的 [第一段, 最後一段+1)
export function coarseAlign(cues: Cue[], chapters: string[]) {
  const offsets: number[] = []
  let T = ''
  for (const c of chapters) {
    offsets.push(T.length)
    T += norm(c)
  }
  const chOf = (k: number) => {
    let lo = 0
    let hi = offsets.length - 1
    let ans = 0
    while (lo <= hi) {
      const mid = (lo + hi) >> 1
      if (offsets[mid] <= k) {
        ans = mid
        lo = mid + 1
      } else hi = mid - 1
    }
    return ans
  }
  const WINDOW = 60000
  let pos = 0
  let hit = 0
  const cueCh: number[] = []
  let last = 0
  for (const c of cues) {
    const n = norm(c.text)
    let k = -1
    if (n.length) {
      k = T.indexOf(n, pos)
      if (k > pos + WINDOW) k = -1
      if (k < 0 && n.length >= 12) {
        const h = T.indexOf(n.slice(0, 10), pos)
        if (h >= 0 && h <= pos + WINDOW) k = h
      }
    }
    if (k >= 0) {
      hit++
      last = chOf(k)
      pos = k + Math.max(1, Math.min(n.length, 10))
    }
    cueCh.push(last)
  }
  const ranges: [number, number][] = chapters.map(() => [0, 0])
  let i = 0
  for (let ch = 0; ch < chapters.length; ch++) {
    const a = i
    while (i < cueCh.length && cueCh[i] === ch) i++
    ranges[ch] = [a, i]
  }
  // 理論上 cueCh 遞增；若有回頭的（對錯），歸到前一章結尾
  if (i < cueCh.length) ranges[chapters.length - 1][1] = cueCh.length
  return { ranges, rate: cues.length ? hit / cues.length : 0 }
}

// 簡體判斷：常見簡繁成對的字，簡體出現得比繁體多就算簡體書
const SIMP = '这们说时会对发国个来过还没么现经进动问实开关长头点体书学东车门见无从为业专'
const TRAD = '這們說時會對發國個來過還沒麼現經進動問實開關長頭點體書學東車門見無從為業專'
export function isSimplified(s: string) {
  let a = 0
  let b = 0
  for (const ch of s) {
    if (SIMP.includes(ch)) a++
    else if (TRAD.includes(ch)) b++
  }
  return a > 20 && a > b * 2
}

// 發表／出版日期：保留原本精度（年、年月、年月日）。帶時區的時間換成台北的日期；
// 沒帶時區的照字面（剪藏的前置欄位本來就是台北時間）。年份早於 1400 或晚於今天＝假日期，丟掉。
export type PubDate = { date: string; prec: 'day' | 'month' | 'year' }
const TPE = 8 * 3600e3
const pad = (n: number) => String(n).padStart(2, '0')
export function parsePubDate(raw: unknown, now = Date.now()): PubDate | null {
  if (raw == null || raw === '') return null
  const m = String(raw).trim().match(/^(\d{4})(?:[-/](\d{1,2})(?:[-/](\d{1,2})(?:[T ](\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*(Z|[+-]\d{2}:?\d{2})?)?)?)?$/i)
  if (!m) return null
  let y = +m[1]
  let mo = m[2] ? +m[2] : 0
  let d = m[3] ? +m[3] : 0
  // 有寫月、日就要合法：00 月、00 日不算「沒寫」
  if (m[2] && (mo < 1 || mo > 12)) return null
  if (m[3] && (d < 1 || new Date(Date.UTC(y, mo - 1, d)).getUTCDate() !== d)) return null
  if (d && m[4] && m[7]) {
    const z = m[7].toUpperCase() === 'Z' ? 0 : (m[7][0] === '-' ? -1 : 1) * (+m[7].slice(1, 3) * 60 + +m[7].slice(-2)) * 60e3
    const t = new Date(Date.UTC(y, mo - 1, d, +m[4], +m[5], +(m[6] ?? 0)) - z + TPE)
    ;[y, mo, d] = [t.getUTCFullYear(), t.getUTCMonth() + 1, t.getUTCDate()]
  }
  const prec = d ? 'day' : mo ? 'month' : 'year'
  const date = prec === 'day' ? `${y}-${pad(mo)}-${pad(d)}` : prec === 'month' ? `${y}-${pad(mo)}` : String(y)
  const today = new Date(now + TPE).toISOString().slice(0, date.length)
  if (y < 1400 || date > today) return null
  return { date, prec }
}

// EPUB 有多個 dc:date：初版日 ＞ 出版日 ＞ 第一個不是假值的
export function pickPubDate(dates: { value: string; event: string }[], now = Date.now()): PubDate | null {
  const ok = (d: { value: string }) => parsePubDate(d.value, now)
  for (const ev of ['original-publication', 'publication']) {
    const p = dates.filter((d) => d.event.toLowerCase() === ev).map(ok).find(Boolean)
    if (p) return p
  }
  return dates.map(ok).find(Boolean) ?? null
}

// 書只顯示到年：版本日期常是電子版或再版的日子，不是初版
export const pubToYear = (p: PubDate): PubDate => ({ date: p.date.slice(0, 4), prec: 'year' })
// 一個作品要顯示的日期。配了有聲文章（podcast、專欄）就只信音檔的上架日：
// 那些 EPUB 的 dc:date 是電子書產生的時間。有聲書的音檔日期不採用（掃描時就沒存）。
type PubMeta = { kind?: string; published?: string; publishedPrec?: PubDate['prec'] } | null | undefined
// full＝排序用，不截到年
export function pubOf(kind: string, m: PubMeta, am: PubMeta, full = false): PubDate | null {
  const own = m?.published ? { date: m.published, prec: m.publishedPrec ?? 'day' } : null
  if (am?.kind === 'article') {
    if (am.published) return { date: am.published, prec: am.publishedPrec ?? 'day' }
    return kind === 'epub' ? null : own
  }
  if (!own) return null
  return kind === 'epub' && !full ? pubToYear(own) : own
}
export const pubLabel = (p: { date: string; prec: string }) => (p.prec === 'year' ? `${p.date} 年` : p.date)
// 閱讀頁那行：只到年＝書的出版年，到月日＝發表日。看精度不看 kind（分享的 podcast 電子書 kind 是 epub）
export const pubText = (p: { date: string; prec: string }) => `${p.prec === 'year' ? '出版' : '發表'} ${pubLabel(p)}`

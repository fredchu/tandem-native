import { parseVtt, type Cue } from '../../shared/text'
import { getJson } from '../lib/api'
import { buildIndex, rangeOf, offsetAt, alignCues, ctxAt, type TextIndex } from './textindex'

export type Item = {
  no?: number | null
  id: string
  kind: 'epub' | 'md' | 'audio'
  realKind: string
  title: string
  author: string
  lang: string
  rawLang?: string
  source: string
  bilingual: boolean
  imageBook: boolean
  simplified: boolean
  chapters: { title: string; chars: number; subs?: { title: string; id: string }[] }[]
  audio: null | {
    id: string
    title: string
    duration: number
    cues: number
    lang: string
    url: string
    vtt: string
    cover: string | null
    cueMap: [number, number][] | null
    alignRate: number | null
  }
  cover: string | null
  description: string
  sourceUrl: string | null
  published?: { date: string; prec: string } | null
  progress: any
  settings: { s2t?: boolean }
}

export type Mark = { id: string; item: string; ch: number; start: number; end: number; quote: string; note: string | null; color: string; updated: number }

const hasHL = typeof CSS !== 'undefined' && 'highlights' in CSS
const PAGE_ANIM_MS = 200

// 一本書的內容層：載章、對齊、畫底色、畫線、算位置。不管畫面長怎樣。
export class Book {
  item: Item
  host: HTMLElement // 會捲動的那張內文卡
  root: HTMLElement // 書的內容放這裡（.bk）
  styleHost: HTMLElement
  cues: Cue[] = []
  ch = -1
  ix: TextIndex | null = null // 整章文字（畫線、位置用）
  aix: TextIndex | null = null // 對齊用（雙語書只算有聲書那種語言）
  spans: ([number, number] | null)[] = [] // 本章每段聲音對到 aix 的哪裡
  cueFrom = 0
  cueTo = 0
  alignRate = 1
  marks: Mark[] = []
  s2t: ((s: string) => string) | null = null
  // 版面方向：y＝上下捲；cols＝雙欄左右翻；vrl＝直排（由右往左）
  flow: 'y' | 'cols' | 'vrl' | 'page' = 'y'
  private hlNow: Range | null = null
  private bodyClasses: string[] = []
  private loadSeq = 0
  private mdUrl: string | null
  private docUrl: ((n: number) => string) | null

  // mdUrl、docUrl：md 內文與 epub 各章從哪裡拿；訪客模式改走分享碼的唯讀入口
  constructor(item: Item, host: HTMLElement, root: HTMLElement, styleHost: HTMLElement, mdUrl: string | null = null, docUrl: ((n: number) => string) | null = null) {
    this.item = item
    this.host = host
    this.root = root
    this.styleHost = styleHost
    this.mdUrl = mdUrl
    this.docUrl = docUrl
  }

  get chapterCount() {
    return this.item.kind === 'epub' ? this.item.chapters.length : 1
  }

  async loadCues() {
    if (!this.item.audio) return
    this.cues = parseVtt(await (await fetch(this.item.audio.vtt)).text())
  }

  // 第幾段聲音在第幾章
  chapterOfCue(i: number) {
    const map = this.item.audio?.cueMap
    if (this.item.kind !== 'epub' || !map) return 0
    for (let c = 0; c < map.length; c++) if (i >= map[c][0] && i < map[c][1]) return c
    // 落在沒有段落的空隙：找前一個有內容的章
    for (let c = map.length - 1; c >= 0; c--) if (map[c][1] <= i && map[c][1] > map[c][0]) return c
    return 0
  }

  async show(n: number) {
    const seq = ++this.loadSeq
    const it = this.item
    let html = ''
    let styles: string[] = []
    let inline = ''
    let bodyClass = ''
    if (it.kind === 'epub') {
      const d = await getJson<{ html: string; styles: string[]; inline: string; bodyClass: string }>(this.docUrl?.(n) ?? `/api/doc/${it.id}/${n}`)
      html = d.html
      styles = d.styles
      inline = d.inline
      bodyClass = d.bodyClass
    } else if (it.kind === 'md') {
      html = (await getJson<{ html: string }>(this.mdUrl ?? `/api/md/${it.id}`)).html
    } else {
      // 段落版：沒有原文（或對不上），直接把逐字稿排成段落
      html = this.cues.map((c, i) => `<p data-cue="${i}">${escapeHtml(c.text)}</p>`).join('')
    }
    if (seq !== this.loadSeq) return false
    this.styleHost.replaceChildren(
      ...styles.map((s) => Object.assign(document.createElement('link'), { rel: 'stylesheet', href: s })),
      Object.assign(document.createElement('style'), { textContent: inline }),
    )
    // 只換書本自己的 class，保留畫面元件加上的樣式識別碼
    this.root.classList.remove(...this.bodyClasses)
    this.bodyClasses = bodyClass.split(/\s+/).filter(Boolean)
    this.root.classList.add(...this.bodyClasses)
    this.root.innerHTML = html
    this.ch = n
    if (this.s2t) convertTree(this.root, this.s2t)
    await waitStyles(this.styleHost)
    this.reindex()
    return true
  }

  reindex() {
    this.ix = buildIndex(this.root)
    const it = this.item
    const zhAudio = it.audio?.lang === 'zh'
    this.aix = it.bilingual ? buildIndex(this.root, zhAudio ? '.src' : '.tgt') : this.ix
    this.spans = []
    this.cueFrom = this.cueTo = 0
    if (!this.cues.length) return
    if (it.kind === 'audio') {
      this.cueFrom = 0
      this.cueTo = this.cues.length
      // 段落版：每段就是一個 p，整段就是範圍
      let k = 0
      this.spans = this.cues.map((c) => {
        const n = [...c.text].filter((ch) => /[\p{L}\p{N}]/u.test(ch)).length
        const s: [number, number] = [k, k + n]
        k += n
        return n ? s : null
      })
      return
    }
    const map = it.audio?.cueMap
    const [a, b] = it.kind === 'epub' && map ? map[this.ch] ?? [0, 0] : [0, this.cues.length]
    this.cueFrom = a
    this.cueTo = b
    const r = alignCues(this.aix, this.cues, a, b)
    this.spans = r.spans
    this.alignRate = r.rate
  }

  hasCue(i: number) {
    return i >= this.cueFrom && i < this.cueTo
  }
  cueRange(i: number): Range | null {
    if (!this.aix || !this.hasCue(i)) return null
    for (let j = i - this.cueFrom; j >= 0; j--) {
      const s = this.spans[j]
      if (s) return rangeOf(this.aix, s[0], s[1])
    }
    return null
  }

  highlight(i: number | null) {
    if (!hasHL) return null
    const r = i == null ? null : this.cueRange(i)
    // Safari 拿掉底色不一定重畫（WebKit 266250）：舊段落所在區塊輕改不透明度逼它重畫
    if (this.hlNow) forceRepaint(this.hlNow)
    CSS.highlights.delete('now')
    this.hlNow = r
    if (r) CSS.highlights.set('now', new Highlight(r))
    return r
  }

  // 畫面上某一點對到第幾段聲音
  cueAtPoint(x: number, y: number) {
    const p = caretAt(x, y)
    if (!p || !this.aix || !this.root.contains(p.node)) return -1
    const k = offsetAt(this.aix, p.node, p.offset)
    let ans = -1
    for (let j = 0; j < this.spans.length; j++) {
      const s = this.spans[j]
      if (!s) continue
      if (s[0] > k) break
      ans = j
    }
    if (ans < 0) ans = this.spans.findIndex(Boolean)
    return ans < 0 ? -1 : this.cueFrom + ans
  }

  // 讀到的地方：橫排看頂端那一行；雙欄看左欄頂端；直排看最右邊那一行
  readPoint() {
    const r = this.host.getBoundingClientRect()
    const cs = getComputedStyle(this.host)
    const pl = parseFloat(cs.paddingLeft) || 0
    const pt = parseFloat(cs.paddingTop) || 0
    const pr = parseFloat(cs.paddingRight) || 0
    if (this.flow === 'cols') {
      // 單欄在寬螢幕會置中，欄不一定貼著卡片左緣：用內文框排版時的左緣（頁面對齊後每頁的欄都在同一處）
      const colLeft = this.root.getBoundingClientRect().left + this.host.scrollLeft
      return { x: Math.max(r.left + pl, colLeft) + 30, y: r.top + pt + 30 }
    }
    if (this.flow === 'vrl') return { x: r.right - pr - 14, y: r.top + pt + 40 }
    // 取樣點要落在內文裡，不能落在章號標籤上
    const top = Math.max(r.top + 24, this.root.getBoundingClientRect().top + 8)
    return { x: r.left + r.width / 2, y: Math.min(top, r.bottom - 8) }
  }

  // 畫面上讀到的地方是第幾段聲音（沒有就 -1）
  topCue() {
    if (!this.spans.length) return -1
    const pt = this.readPoint()
    const i = this.cueAtPoint(pt.x, pt.y)
    if (i >= 0) return i
    // 取樣點落在內文外（例如捲到章尾）：用捲動比例決定是章首還是章尾那段
    return this.frac > 0.5 ? this.cueTo - 1 : this.cueFrom
  }

  // 本章捲到幾成（0～1），三種方向都通用
  get frac() {
    const h = this.host
    if (this.flow === 'y' || this.flow === 'page') {
      const max = h.scrollHeight - h.clientHeight
      return max > 0 ? h.scrollTop / max : 1
    }
    const max = h.scrollWidth - h.clientWidth
    return max > 0 ? Math.abs(h.scrollLeft) / max : 1
  }
  // 一屏放得下的章節同時是章首與章尾
  atStart() {
    const h = this.host
    const vertical = this.flow === 'y' || this.flow === 'page'
    const max = vertical ? h.scrollHeight - h.clientHeight : h.scrollWidth - h.clientWidth
    const distance = vertical ? h.scrollTop : Math.abs(h.scrollLeft)
    if (this.flow === 'page') return max <= 1 || distance <= 2
    return max <= 0 || distance / max < 0.005
  }
  atEnd() {
    const h = this.host
    const vertical = this.flow === 'y' || this.flow === 'page'
    const max = vertical ? h.scrollHeight - h.clientHeight : h.scrollWidth - h.clientWidth
    const distance = vertical ? h.scrollTop : Math.abs(h.scrollLeft)
    // 單欄翻頁：瀏覽器常把最底停在差一像素的地方，比例容差在長章又太寬，會吃掉最後幾行
    if (this.flow === 'page') return max <= 1 || distance >= max - 2
    return max <= 0 || distance / max > 0.995
  }
  set frac(f: number) {
    const h = this.host
    if (this.flow === 'y' || this.flow === 'page') {
      if (this.flow === 'page') this.stopAnim()
      h.scrollTop = f * (h.scrollHeight - h.clientHeight)
      if (this.flow === 'page') {
        if (f < 0.999) this.alignPage()
        this.clip()
      }
    }
    else {
      const x = f * (h.scrollWidth - h.clientWidth)
      h.scrollLeft = this.flow === 'vrl' ? -x : x
      this.snap()
    }
  }
  // 單欄、雙欄：停在兩頁中間的話，對回最近的整頁
  snap() {
    if (this.flow === 'page') {
      this.stopAnim()
      this.alignPage()
      this.clip()
      return
    }
    if (this.flow !== 'cols') return
    const h = this.host
    const step = this.pageStep()
    const end = h.scrollWidth - h.clientWidth
    if (h.scrollLeft >= end - 1) return // 停在最後（可能差半頁）就留著，對回整頁會退到前一頁
    const x = Math.round(Math.round(h.scrollLeft / step) * step)
    if (Math.abs(x - h.scrollLeft) > 1) h.scrollLeft = Math.min(end, x)
  }
  resetScroll() {
    this.stopAnim()
    this.host.scrollTop = 0
    this.host.scrollLeft = 0
    // 捲回開頭不一定會觸發捲動事件，遮罩要在這裡重算
    this.clip()
  }

  // 元素開頭在整章文字索引中的位置，不受排版方向影響
  elementOffset(el: Element) {
    if (!this.ix || !this.root.contains(el)) return -1
    return offsetAt(this.ix, el, 0)
  }

  topPos() {
    if (!this.ix) return { off: 0, ctx: '', frac: 0 }
    const frac = this.frac
    const pt = this.readPoint()
    const p = caretAt(pt.x, pt.y)
    if (!p || !this.root.contains(p.node)) return { off: Math.round(frac * this.ix.T.length), ctx: '', frac }
    const off = offsetAt(this.ix, p.node, p.offset)
    return { off, ctx: ctxAt(this.ix, off), frac }
  }

  // 翻一頁（d＝+1 往後、-1 往前）
  // smooth：滑過去。直排翻頁要先量再遮半行，一律直接換
  private goal = -1
  private animFrame: number | null = null
  private animDone: (() => void) | null = null
  // 單欄翻頁的滑入動畫：底下是直的長頁面，但看起來要像左右翻
  private slide: Animation | null = null
  private animTarget = 0
  private animAxis: 'scrollLeft' | 'scrollTop' = 'scrollLeft'

  // 停下動畫並直接到終點：停在半路會落在兩頁中間，接著翻頁時從半路四捨五入會少翻一頁
  stopAnim() {
    // 滑入動畫直接跳到終點；遮罩在滑之前就算好了，不用重算
    const slide = this.slide
    this.slide = null
    slide?.finish()
    if (this.animFrame === null) return
    cancelAnimationFrame(this.animFrame)
    this.animFrame = null
    this.host[this.animAxis] = this.animTarget
    const done = this.animDone
    this.animDone = null
    done?.()
  }

  // 固定時間翻頁；連續翻頁時取消上一段，從目前位置滑向新目標
  private animatePage(axis: 'scrollLeft' | 'scrollTop', target: number, done: (() => void) | null = null) {
    // 接著上一段滑：只取消、不跳到上一段終點，畫面才不會頓一下
    if (this.animFrame !== null) cancelAnimationFrame(this.animFrame)
    const h = this.host
    const from = h[axis]
    const start = performance.now()
    this.animDone = done
    this.animTarget = target
    this.animAxis = axis
    const frame = (now: number) => {
      const t = Math.min(1, (now - start) / PAGE_ANIM_MS)
      h[axis] = t === 1 ? target : from + (target - from) * (1 - (1 - t) ** 3)
      this.animFrame = t < 1 ? requestAnimationFrame(frame) : null
      if (t === 1) {
        const complete = this.animDone
        this.animDone = null
        complete?.()
      }
    }
    this.animFrame = requestAnimationFrame(frame)
  }

  page(d: number, smooth = false) {
    const h = this.host
    if (!smooth) this.stopAnim()
    if (this.flow === 'y') {
      const delta = d * (h.clientHeight - 48)
      if (!smooth) return h.scrollBy({ top: delta, behavior: 'auto' })
      const from = this.animFrame !== null ? this.animTarget : h.scrollTop
      return this.animatePage('scrollTop', Math.max(0, Math.min(h.scrollHeight - h.clientHeight, from + delta)))
    }
    if (this.flow === 'page') {
      this.stopAnim()
      this.root.style.clipPath = ''
      const e = this.pageEdges()
      const height = e.bottom - e.top
      const from = h.scrollTop
      let target: number
      if (d > 0) {
        const cut = this.lineAtY(e.bottom)
        target = from + Math.max(40, Math.round((cut?.top ?? e.bottom) - e.top))
      } else {
        h.scrollTop = from - Math.max(40, Math.round(height))
        this.alignPage()
        target = Math.min(from - 40, h.scrollTop)
      }
      target = Math.max(0, Math.min(Math.max(0, h.scrollHeight - h.clientHeight), target))
      if (Math.abs(target - from) < 1) {
        h.scrollTop = from
        this.clip()
        return
      }
      h.scrollTop = target
      this.clip()
      // 先換到新的一頁，再讓它從旁邊滑進來：往後翻從右邊進、往前翻從左邊進
      if (smooth) {
        const w = this.host.clientWidth
        const slide = this.root.animate([{ transform: `translateX(${d > 0 ? w : -w}px)` }, { transform: 'none' }], {
          duration: PAGE_ANIM_MS,
          easing: 'cubic-bezier(0.215, 0.61, 0.355, 1)',
        })
        this.slide = slide
        // 結束通知會晚一點才到：已經被打斷或換成下一段動畫的，就不要動
        slide.onfinish = () => {
          if (this.slide !== slide) return
          this.slide = null
          this.clip()
        }
      }
      return
    }
    if (this.flow === 'vrl') return this.vrlPage(d)
    // 用「第幾頁」算目標位置：每次都從頭乘，不累加；累加的話小數點誤差一頁一頁疊上去，翻久了整欄會偏一邊
    // 滑動還沒停又翻一次：從上次要去的那頁接著算，不從滑到一半的位置算（不然會少翻一頁）
    const step = this.pageStep()
    // 欄數是單數時，最遠只捲得到差半頁的地方（例如 2.48 頁）：那裡也算一頁，要無條件進位，
    // 四捨五入會把它丟掉，最後一欄永遠翻不到
    const end = h.scrollWidth - h.clientWidth
    const max = Math.max(0, Math.ceil((end - 1) / step))
    const from = smooth && this.animFrame !== null && this.goal >= 0 ? this.goal : Math.abs(h.scrollLeft) >= end - 1 ? max : Math.round(h.scrollLeft / step)
    this.goal = Math.max(0, Math.min(max, from + d))
    const target = Math.min(end, Math.round(this.goal * step))
    if (smooth) this.animatePage('scrollLeft', target)
    else h.scrollTo({ left: target, behavior: 'auto' })
  }

  // ---------- 直排翻頁：每頁都是完整的幾行，不切半行 ----------
  // 直排的行距不一定整齊（標題大、段落有間距），所以不用固定寬度，
  // 而是看畫面邊緣有沒有被切到的那一行：左緣的遮掉、下一頁從它開始；往回翻時右緣的整行拉進來。
  private vrlEdge = 0
  private edges() {
    const r = this.host.getBoundingClientRect()
    const cs = getComputedStyle(this.host)
    return { l: r.left + parseFloat(cs.paddingLeft), r: r.right - parseFloat(cs.paddingRight), top: r.top, bottom: r.bottom, left0: r.left, right0: r.right }
  }
  // 某條直線上被切到的那一行：回傳它的邊界。
  // 先找座標上的元素，再列出它每一行的方框來比（Safari 直排時用座標找字不可靠）
  private lineAcross(x: number) {
    const e = this.edges()
    let best: DOMRect | null = null
    const seen = new Set<Element>()
    const rg = document.createRange()
    for (let y = e.top + 20; y < e.bottom - 10; y += 24) {
      const el = document.elementFromPoint(x, y)
      if (!el || !this.root.contains(el) || seen.has(el)) continue
      seen.add(el)
      rg.selectNodeContents(el)
      for (const rc of rg.getClientRects()) {
        if (rc.width && rc.left < x - 1 && rc.right > x + 1 && (!best || rc.right > best.right)) best = rc
      }
    }
    return best
  }
  private pageEdges() {
    const r = this.host.getBoundingClientRect()
    const cs = getComputedStyle(this.host)
    return {
      left: r.left + (parseFloat(cs.paddingLeft) || 0),
      right: r.right - (parseFloat(cs.paddingRight) || 0),
      top: r.top + (parseFloat(cs.paddingTop) || 0),
      bottom: r.bottom - (parseFloat(cs.paddingBottom) || 0),
      top0: r.top,
      bottom0: r.bottom,
    }
  }
  // 單欄翻頁：某條橫線上被切到的那一行（沒有就 null）。
  // 只量元素自己的文字行與圖片：段落、區塊容器的外框蓋好幾行，量到它會把整段當成一行。
  // 比半頁還高的（大圖）不算，翻頁時整頁跳過去。
  private lineAtY(y: number) {
    const e = this.pageEdges()
    const half = (e.bottom - e.top) / 2
    let best: DOMRect | null = null
    const seen = new Set<Element>()
    const rg = document.createRange()
    for (let x = e.left + 10; x < e.right - 10; x += 24) {
      // elementsFromPoint 會穿過蓋在上面的面板、提示列，挑內文裡最深的那個
      const el = document.elementsFromPoint(x, y).find((n) => n !== this.root && this.root.contains(n))
      if (!el || seen.has(el)) continue
      seen.add(el)
      const rects: DOMRect[] = []
      if (el instanceof SVGElement) rects.push((el.ownerSVGElement ?? el).getBoundingClientRect())
      else if (/^(IMG|VIDEO|CANVAS|HR)$/.test(el.tagName)) rects.push(el.getBoundingClientRect())
      else
        for (const n of el.childNodes) {
          if (n.nodeType !== Node.TEXT_NODE || !n.textContent?.trim()) continue
          rg.selectNodeContents(n)
          rects.push(...rg.getClientRects())
        }
      for (const rc of rects) {
        if (rc.height && rc.height <= half && rc.top < y - 1 && rc.bottom > y + 1 && (!best || rc.top < best.top)) best = rc
      }
    }
    return best
  }
  // 單欄翻頁：遮罩之後真正看得到的上下界（跟讀用它判斷那句看不看得到）
  private visTop = 0
  private visBottom = 0
  private alignPage() {
    this.root.style.clipPath = ''
    const e = this.pageEdges()
    const cut = this.lineAtY(e.top)
    if (cut) this.host.scrollTop += cut.top - e.top
  }
  clip() {
    if (this.flow === 'page') {
      // 新的一頁正在滑進來：遮罩已經在滑之前算好，文字在動時量會量錯，滑完再算
      if (this.slide) return
      this.host.style.clipPath = ''
      this.root.style.clipPath = ''
      // 卡片上下留白也會露出內容：頂端遮到被切那行的底，底部遮到被切那行的頂
      const e = this.pageEdges()
      const top = this.lineAtY(e.top)
      const bottom = this.lineAtY(e.bottom)
      this.visTop = top ? top.bottom : e.top
      this.visBottom = bottom ? bottom.top : e.bottom
      // 遮罩套在內文上，不套在卡片上：套卡片會連白底一起遮掉，文字看起來貼著上下邊緣（12-07 實機）
      const rr = this.root.getBoundingClientRect()
      const t = Math.ceil(this.visTop - rr.top)
      const b = Math.floor(this.visBottom - rr.top)
      this.root.style.clipPath = `polygon(-100vw ${t}px, 200vw ${t}px, 200vw ${b}px, -100vw ${b}px)`
      return
    }
    if (this.flow !== 'vrl') {
      this.host.style.clipPath = ''
      this.root.style.clipPath = ''
      return
    }
    this.host.style.clipPath = '' // 被遮住的地方點不到東西，量之前先拿掉
    this.root.style.clipPath = ''
    const e = this.edges()
    const cut = this.lineAcross(e.l)
    this.vrlEdge = cut ? cut.right : 0
    const left = (cut ? cut.right : e.l) - e.left0
    this.host.style.clipPath = `inset(0 ${Math.max(0, e.right0 - e.r)}px 0 ${Math.max(0, left)}px)`
  }
  private vrlPage(d: number) {
    this.clip() // 翻頁前先量一次：字型晚到、版面變過，舊的量測就不準
    const e = this.edges()
    if (d > 0) {
      // 下一頁的右緣＝這一頁被切掉那行的右邊（沒有被切的行就是左緣）
      const step = e.r - (this.vrlEdge || e.l)
      this.host.scrollBy({ left: -Math.max(40, Math.round(step)), behavior: 'auto' })
    } else {
      this.host.scrollBy({ left: Math.round(e.r - e.l), behavior: 'auto' })
      this.host.style.clipPath = ''
      const cut = this.lineAcross(e.r)
      if (cut) this.host.scrollBy({ left: -Math.round(e.r - cut.left), behavior: 'auto' })
    }
    this.clip()
  }
  // 雙欄：欄數是單數時，在章尾補一欄空白，讓最後一頁也是完整兩欄。
  // 不補的話 Chromium 最後一頁只捲得到差半頁的地方，整頁偏右、露出欄線（12-07 實測偏 22 點）
  padCols() {
    this.root.querySelectorAll(':scope > .tandem-colpad, :scope > .tandem-colend').forEach((el) => el.remove())
    this.root.style.position = ''
    if (this.flow !== 'cols') return
    const cs = getComputedStyle(this.root)
    const gap = parseFloat(cs.columnGap) || 0
    const inner = this.root.getBoundingClientRect().width - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0)
    const colW = (inner - gap) / 2
    if (colW <= 0) return
    const n = Math.round((this.root.scrollWidth + gap) / (colW + gap))
    if (n % 2) {
      const pad = document.createElement('div')
      pad.className = 'tandem-colpad'
      pad.setAttribute('aria-hidden', 'true')
      pad.style.cssText = 'break-before:column;height:1px;margin:0;padding:0'
      this.root.append(pad)
    }
    // Chromium 算捲動寬度時漏掉卡片右邊的留白，最後一頁會差這一截（Safari 有算，不用補）：
    // 量實際能捲多遠，跟「最後一頁的起點」比，不夠才在最後一欄右邊放一個看不見的點撐開
    const pages = Math.ceil(n / 2)
    const short = Math.round((pages - 1) * this.pageStep()) - (this.host.scrollWidth - this.host.clientWidth)
    if (short <= 0) return
    this.root.style.position = 'relative'
    const end = document.createElement('div')
    end.className = 'tandem-colend'
    end.setAttribute('aria-hidden', 'true')
    end.style.cssText = `position:absolute;top:0;left:${this.root.scrollWidth + short - 1}px;width:1px;height:1px;pointer-events:none`
    this.root.append(end)
  }
  pageStep() {
    const h = this.host
    if (this.flow === 'cols') {
      const cs = getComputedStyle(this.root)
      const gap = parseFloat(cs.columnGap) || 0
      // 欄是排在內距裡面的，翻一頁的寬度要扣掉內距；寬度要帶小數（clientWidth 會四捨五入成整數）
      return this.root.getBoundingClientRect().width - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0) + gap
    }
    return h.clientWidth - 40
  }

  scrollToOff(off: number, smooth = false) {
    if (!this.ix) return
    const r = rangeOf(this.ix, Math.min(off, this.ix.T.length - 1), Math.min(off + 1, this.ix.T.length))
    if (r) this.scrollToRange(r, 'top', smooth)
  }

  scrollToRange(r: Range, where: 'top' | 'center', smooth: boolean) {
    if (this.flow === 'page') this.stopAnim()
    const rr = r.getBoundingClientRect()
    const hr = this.host.getBoundingClientRect()
    const behavior = smooth ? 'smooth' : 'auto'
    if (this.flow === 'y') {
      const y = where === 'top' ? rr.top - hr.top - 20 : rr.top - hr.top - (hr.height - Math.min(rr.height, hr.height * 0.6)) * 0.38
      this.host.scrollBy({ top: y, behavior })
    } else if (this.flow === 'page') {
      const e = this.pageEdges()
      const h = this.host
      h.scrollTop += rr.top - e.top - (where === 'center' ? (e.bottom - e.top) * 0.38 : 0)
      if (h.scrollTop < h.scrollHeight - h.clientHeight - 2) this.alignPage()
      this.clip()
    } else if (this.flow === 'cols') {
      // 對齊到整頁，不要停在兩欄中間
      const step = this.pageStep()
      const target = this.host.scrollLeft + rr.left - hr.left
      // 欄數是單數時，最後一頁只能捲到差半頁的地方：落在那一段就直接捲到底，不然最後一欄永遠看不到、進度停在半路
      const max = this.host.scrollWidth - this.host.clientWidth
      const left = target >= max - 1 ? max : Math.round(Math.floor((target + 1) / step) * step)
      this.host.scrollTo({ left, behavior })
    } else {
      const dx = where === 'top' ? rr.right - hr.right + 30 : rr.right - hr.right + hr.width * 0.3
      this.host.scrollBy({ left: dx, behavior: 'auto' })
      // 對齊：右緣被切到的行整行拉進畫面，再遮左緣
      this.host.style.clipPath = ''
      const e = this.edges()
      const cut = this.lineAcross(e.r)
      if (cut) this.host.scrollBy({ left: -Math.round(e.r - cut.left), behavior: 'auto' })
      this.clip()
    }
  }

  inView(r: Range) {
    const rr = r.getBoundingClientRect()
    const hr = this.host.getBoundingClientRect()
    if (this.flow === 'page') return rr.bottom > this.visTop + 8 && rr.top < this.visBottom - 8
    if (this.flow === 'y') return rr.bottom > hr.top + 8 && rr.top < hr.bottom - 8
    return rr.right > hr.left + 8 && rr.left < hr.right - 8
  }

  // ---------- 畫線與備註 ----------
  selectionMark(): { start: number; end: number; quote: string } | null {
    const sel = getSelection()
    if (!sel || sel.isCollapsed || !sel.rangeCount || !this.ix) return null
    const r = sel.getRangeAt(0)
    if (!this.root.contains(r.commonAncestorContainer)) return null
    const start = offsetAt(this.ix, r.startContainer, r.startOffset)
    const end = offsetAt(this.ix, r.endContainer, r.endOffset)
    if (end <= start) return null
    const fragment = r.cloneContents()
    for (const el of fragment.querySelectorAll('script, style, template, [data-ui], a[role="doc-noteref"], a[epub\\:type*="noteref"], sup:has(a)')) el.remove()
    return { start, end, quote: (fragment.textContent ?? '').trim().slice(0, 2000) }
  }

  markAtPoint(x: number, y: number): Mark | null {
    const p = caretAt(x, y)
    if (!p || !this.ix || !this.root.contains(p.node)) return null
    const k = offsetAt(this.ix, p.node, p.offset)
    return this.marks.find((m) => m.ch === this.ch && k >= m.start && k < m.end) ?? null
  }

  paintMarks() {
    if (!hasHL || !this.ix) return []
    const lines: Range[] = []
    const notes: Range[] = []
    const pins: { mark: Mark; top: number }[] = []
    const hostTop = this.root.getBoundingClientRect().top
    for (const m of this.marks) {
      if (m.ch !== this.ch) continue
      const r = rangeOf(this.ix, m.start, Math.min(m.end, this.ix.T.length))
      if (!r) continue
      lines.push(r)
      if (m.note) {
        notes.push(r)
        if (this.flow === 'y') pins.push({ mark: m, top: r.getClientRects()[0]?.top - hostTop || 0 })
      }
    }
    CSS.highlights.set('mark', new Highlight(...lines))
    CSS.highlights.set('note', new Highlight(...notes))
    return pins
  }

  destroy() {
    this.stopAnim()
    if (!hasHL) return
    CSS.highlights.delete('now')
    CSS.highlights.delete('mark')
    CSS.highlights.delete('note')
  }
}

export function caretAt(x: number, y: number): { node: Node; offset: number } | null {
  const d = document as any
  if (d.caretPositionFromPoint) {
    const p = d.caretPositionFromPoint(x, y)
    if (p) return { node: p.offsetNode, offset: p.offset }
  } else if (d.caretRangeFromPoint) {
    const r = d.caretRangeFromPoint(x, y)
    if (r) return { node: r.startContainer, offset: r.startOffset }
  }
  return null
}

function forceRepaint(r: Range) {
  const n = r.commonAncestorContainer
  const el = (n.nodeType === 1 ? n : n.parentElement) as HTMLElement | null
  if (!el) return
  el.style.opacity = '0.999'
  requestAnimationFrame(() => requestAnimationFrame(() => (el.style.opacity = '')))
}

function escapeHtml(s: string) {
  return s.replace(/[&<>]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' })[c]!)
}

function waitStyles(host: HTMLElement) {
  const links = [...host.querySelectorAll('link')] as HTMLLinkElement[]
  return Promise.all(
    links.map(
      (l) =>
        new Promise<void>((res) => {
          if (l.sheet) return res()
          l.addEventListener('load', () => res(), { once: true })
          l.addEventListener('error', () => res(), { once: true })
          setTimeout(res, 3000)
        }),
    ),
  )
}

export function convertTree(root: Element, f: (s: string) => string) {
  const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
  for (let n: Node | null; (n = w.nextNode()); ) {
    const t = n as Text
    if (/[㐀-鿿]/.test(t.data)) t.data = f(t.data)
  }
}

let converter: Promise<(s: string) => string> | null = null
export function getS2T() {
  if (!converter) {
    converter = import('opencc-js/cn2t').then((m: any) => m.Converter({ from: 'cn', to: 'twp' }))
  }
  return converter
}

export type IndexTree<N> = {
  children: (node: N) => N[]
  tag: (node: N) => string
  attr: (node: N, name: string) => string | null
  text: (node: N) => string
}

export function indexWords(s: string) {
  let out = ''
  for (const ch of s) if (/[\p{L}\p{N}]/u.test(ch)) {
    const lower = ch.toLowerCase()
    out += lower.length === ch.length ? lower : ch
  }
  return out
}

// 畫線與進度都數字母、數字，不數排版空白；兩端共用遍歷規則，避免重定位落在別的字上。
export function indexTree<N>(root: N, tree: IndexTree<N>, skip?: (node: N) => boolean) {
  const nodes: N[] = []
  const ni: number[] = []
  const off: number[] = []
  let T = ''
  const hasAnchor = (n: N): boolean => tree.children(n).some((c) => tree.tag(c) === 'a' || hasAnchor(c))
  const visit = (n: N) => {
    const tag = tree.tag(n)
    if (tag === 'script' || tag === 'style' || tag === 'template' || tree.attr(n, 'data-ui') !== null || skip?.(n)) return
    if (tag === 'a' && (tree.attr(n, 'role') === 'doc-noteref' || /noteref/.test(tree.attr(n, 'epub:type') ?? ''))) return
    if (tag === 'sup' && hasAnchor(n)) return
    if (tag === '#text') {
      const s = tree.text(n)
      let used = false
      for (let i = 0; i < s.length; i++) {
        const cp = s.codePointAt(i)!
        const ch = String.fromCodePoint(cp)
        const word = indexWords(ch)
        if (word) {
          if (!used) { nodes.push(n); used = true }
          T += word
          for (let k = 0; k < ch.length; k++) { ni.push(nodes.length - 1); off.push(i + k) }
        }
        if (cp > 0xffff) i++
      }
    } else for (const c of tree.children(n)) visit(c)
  }
  visit(root)
  return { T, nodes, ni: Int32Array.from(ni), off: Int32Array.from(off) }
}

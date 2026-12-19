// Build identities are the fingerprinted module URLs emitted by Vite.
function modulePath(src: string | undefined): string | null {
  return src?.match(/^\.?(\/assets\/.+\.js)$/)?.[1] ?? null
}

export function currentScriptPath(): string | null {
  for (const script of document.querySelectorAll('script[type="module"][src]')) {
    const path = modulePath(script.getAttribute('src') ?? undefined)
    if (path) return path
  }
  return null
}

export function scriptFromHtml(html: string): string | null {
  for (const tag of html.matchAll(/<script\b[^>]*>/gi)) {
    const attrs = new Map<string, string>()
    for (const attr of tag[0].matchAll(/\s([^\s=/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/g)) {
      attrs.set(attr[1].toLowerCase(), attr[2] ?? attr[3] ?? attr[4])
    }
    const path = modulePath(attrs.get('src'))
    if (attrs.get('type') === 'module' && path) return path
  }
  return null
}

export function isNewer(current: string | null, remote: string | null): boolean {
  return current !== null && remote !== null && current !== remote
}

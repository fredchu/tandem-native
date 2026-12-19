import CoreGraphics

// 分組底片跟著手指走：progress 是小數的頁碼，位置與寬度在左右兩組之間線性內插
enum Indicator {
    static func frame(progress: Double, frames: [CGRect]) -> CGRect? {
        guard let first = frames.first else { return nil }
        guard frames.count > 1 else { return first }
        let p = min(max(progress, 0), Double(frames.count - 1))
        let i = min(Int(p), frames.count - 2)
        let t = p - Double(i)
        let a = frames[i], b = frames[i + 1]
        return CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY, width: a.width + (b.width - a.width) * t, height: a.height)
    }

    // 讓底片留在分組列中間；到頭到尾就靠邊
    static func offset(center: CGFloat, viewport: CGFloat, content: CGFloat) -> CGFloat {
        min(max(center - viewport / 2, 0), max(content - viewport, 0))
    }

    // 每組要多撐開幾點，邊緣才會切在某一組的字上；全部裝得下就是 0。
    // 切在四分之三處：看得出被切掉，但中心還露著，點得到，旁白也按得到
    static func stretch(words: [Double], room: Double) -> Double {
        let widths = words.map { max($0 + 28, 44) }
        guard room > 0, 8 + widths.reduce(0, +) + 2 * Double(widths.count - 1) > room else { return 0 }
        var x = 4.0, best = 0.0
        for (i, w) in widths.enumerated() {
            let cut = x + w / 2 + words[i] / 4
            if cut > room { break }
            best = (room - cut) / (Double(i) + 0.5)
            x += w + 2
        }
        return best
    }

    // 旁白上下滑一次換一組；到底就不動
    static func step(from id: String, by n: Int, in ids: [String]) -> String? {
        guard let i = ids.firstIndex(of: id), ids.indices.contains(i + n) else { return nil }
        return ids[i + n]
    }
}

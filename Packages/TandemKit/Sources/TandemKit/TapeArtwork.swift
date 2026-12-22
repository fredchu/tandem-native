#if os(iOS) || os(visionOS)
  import UIKit

  // 沒有書封時，鎖定畫面用的卡帶圖：三色條、編號、標題、兩個捲盤。顏色是卡帶主題的。
  enum TapeArtwork {
    @MainActor static func draw(id: String, number: Int?, title: String) -> UIImage {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600), format: format).image { context in
        func fill(_ hex: Int, _ rect: CGRect) { color(hex).setFill(); context.fill(rect) }
        fill(0x2A1C15, CGRect(x: 0, y: 0, width: 600, height: 600))
        // 標籤
        let label = CGRect(x: 40, y: 40, width: 520, height: 320)
        context.cgContext.saveGState()
        UIBezierPath(roundedRect: label, cornerRadius: 16).addClip()
        fill(0xFFFFFF, label)
        let colors = [0xE4572E, 0xF2B705, 0x1D5FA8]
        let turn = (Int(id.dropFirst(6).prefix(2), radix: 16) ?? 0) % 3  // 跟書櫃上的色條同一個順序
        for n in 0..<3 {
          fill(colors[(n + turn) % 3], CGRect(x: 40 + CGFloat(n) * 520 / 3, y: 40, width: 520 / 3 + 1, height: 20))
        }
        context.cgContext.restoreGState()
        write("TND-" + (number.map { String(format: "%03d", $0) } ?? "···"), 28, .semibold, 0x6E6E6E,
          CGRect(x: 68, y: 80, width: 464, height: 36))
        write(title, 50, .bold, 0x1A1A1A, CGRect(x: 68, y: 126, width: 464, height: 212))
        // 捲盤
        for x in [190.0, 410.0] {
          let reel = UIBezierPath(arcCenter: CGPoint(x: x, y: 465), radius: 70, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
          color(0x5A3B2C).setFill()
          UIColor.white.setStroke()
          reel.lineWidth = 8
          reel.fill()
          reel.stroke()
          let hub = UIBezierPath(arcCenter: CGPoint(x: x, y: 465), radius: 22, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
          for k in 0..<3 {
            let angle = Double(k) * 2 * .pi / 3 - .pi / 2
            hub.move(to: CGPoint(x: x + cos(angle) * 7, y: 465 + sin(angle) * 7))
            hub.addLine(to: CGPoint(x: x + cos(angle) * 22, y: 465 + sin(angle) * 22))
          }
          hub.lineWidth = 7
          hub.stroke()
        }
      }
    }
    private static func color(_ hex: Int) -> UIColor {
      UIColor(
        red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    private static func write(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight, _ hex: Int, _ rect: CGRect) {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byWordWrapping
      (text as NSString).draw(
        with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(hex), .paragraphStyle: style],
        context: nil)
    }
  }
#endif

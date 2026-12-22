// 畫面上怎麼稱呼手上這台。手機版的字不變，眼鏡版換成「眼鏡」。
public enum Device {
  #if os(visionOS)
    public static let name = "眼鏡"
    public static let icon = "visionpro"
    public static let iconSlash = "visionpro.slash"
    public static let keySide = 60.0  // 按鍵可點範圍的邊長
  #else
    public static let name = "手機"
    public static let icon = "iphone"
    public static let iconSlash = "iphone.slash"
    public static let keySide = 44.0
  #endif
  /// 「這台手機」「這支手機」；眼鏡一律「這副眼鏡」。
  public static func this(_ unit: String = "台") -> String {
    #if os(visionOS)
      "這副" + name
    #else
      "這" + unit + name
    #endif
  }
}

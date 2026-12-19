import Testing

@testable import TandemKit

// 電腦與模擬器上一律靜音；只關聲音，不動音量，睡眠定時的漸小聲照舊。
@MainActor @Test func systemPlayerIsMutedOnThisMachine() {
  let p = SystemPlayer()
  #expect(p.player.isMuted && p.volume == 1)
}

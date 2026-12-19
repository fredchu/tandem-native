import AVFoundation

enum SoundEvent {
  case ready, ended, stalled, control, tick
  case failed(ReaderError)
}

@MainActor protocol SoundPlayer: AnyObject {
  var control: AVPlayer.TimeControlStatus { get }
  var position: Double { get }
  var length: Double? { get }
  var rate: Double { get set }
  var volume: Double { get set }
  var heard: (SoundEvent) -> Void { get set }
  func open(_ url: URL)
  func seek(_ seconds: Double) async -> Bool
  func play()
  func pause()
  func close()
}

// 真的出聲。換過音檔之後，舊音檔的消息一律不傳出去。
@MainActor final class SystemPlayer: SoundPlayer {
  var heard: (SoundEvent) -> Void = { _ in }
  var rate = 1.0 {
    didSet {
      player.defaultRate = Float(rate)
      if player.rate != 0 { player.rate = Float(rate) }
    }
  }
  var volume: Double {
    get { Double(player.volume) }
    set { if player.volume != Float(newValue) { player.volume = Float(newValue) } }
  }
  let player = AVPlayer()
  private var watches = [NSKeyValueObservation](), notes = [NSObjectProtocol]()
  private var status: NSKeyValueObservation?, clock: Any?

  init() {
    #if targetEnvironment(simulator) || os(macOS)
      player.isMuted = true  // 測試不出聲，真的手機才出聲
    #endif
    #if os(iOS)
      player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
    #endif
    status = player.observe(\.timeControlStatus) { [weak self] _, _ in
      Task { @MainActor in self?.heard(.control) }
    }
    clock = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 4), queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.heard(.tick) } }
  }
  isolated deinit {
    close()
    if let clock { player.removeTimeObserver(clock) }
  }
  var control: AVPlayer.TimeControlStatus { player.timeControlStatus }
  var position: Double {
    let s = player.currentTime().seconds
    return s.isFinite ? max(0, s) : 0
  }
  var length: Double? {
    player.currentItem.map(\.duration.seconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
  }
  func open(_ url: URL) {
    close()
    let item = AVPlayerItem(
      asset: AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL]))
    let tell: @MainActor (AVPlayerItem?, SoundEvent) -> Void = { [weak self] from, event in
      if let self, from === player.currentItem { heard(event) }
    }
    watches = [
      item.observe(\.status) { item, _ in
        Task { @MainActor in
          switch item.status {
          case .readyToPlay: tell(item, .ready)
          case .failed: tell(item, .failed(Self.reason(item.error)))
          default: break
          }
        }
      }
    ]
    func on(_ name: Notification.Name, _ event: @escaping @Sendable (Notification) -> SoundEvent) {
      notes.append(
        NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak item] note in
          let event = event(note)
          MainActor.assumeIsolated { tell(item, event) }
        })
    }
    on(AVPlayerItem.didPlayToEndTimeNotification) { _ in .ended }
    on(AVPlayerItem.playbackStalledNotification) { _ in .stalled }
    on(AVPlayerItem.failedToPlayToEndTimeNotification) {
      .failed(Self.reason($0.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error))
    }
    player.replaceCurrentItem(with: item)
  }
  func seek(_ seconds: Double) async -> Bool {
    player.currentItem?.cancelPendingSeeks()
    return await player.seek(
      to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  }
  func play() { player.play() }  // 照 defaultRate 的速度開始
  func pause() { player.pause() }
  func close() {
    watches = []
    notes.forEach(NotificationCenter.default.removeObserver)
    notes = []
    player.pause()
    player.replaceCurrentItem(with: nil)
  }
  // 播放器把真正的原因包在裡面，一層一層找網路錯誤。
  nonisolated static func reason(_ error: Error?) -> ReaderError {
    var next = error as NSError?
    while let e = next {
      if e.domain == NSURLErrorDomain {
        let broken = [
          NSURLErrorFileDoesNotExist, NSURLErrorBadURL, NSURLErrorUnsupportedURL, NSURLErrorCannotDecodeContentData,
          NSURLErrorNoPermissionsToReadFile,
        ]
        return broken.contains(e.code) ? .unreadable : .notOnDevice
      }
      next = e.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return .unreadable
  }
}

// 不出聲，只讓時間照速度往前。示範模式用。
@MainActor final class SilentPlayer: SoundPlayer {
  var heard: (SoundEvent) -> Void = { _ in }
  var rate = 1.0, volume = 1.0
  private(set) var control = AVPlayer.TimeControlStatus.paused, position = 0.0
  var length: Double?
  private var clock: Task<Void, Never>?
  var runsByItself = true  // 測試改成自己叫 step
  func open(_ url: URL) { heard(.ready) }
  func seek(_ seconds: Double) async -> Bool {
    position = seconds
    return true
  }
  func play() {
    control = .playing
    clock?.cancel()
    guard runsByItself else { return }
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .milliseconds(250))) != nil { self?.step(0.25) }
    }
  }
  func step(_ seconds: Double) {
    guard control == .playing else { return }
    position = min(position + seconds * rate, length ?? .infinity)
    heard(.tick)
    if position == length { pause(); heard(.ended) }
  }
  func pause() {
    control = .paused
    clock?.cancel()
  }
  func close() { pause() }
}

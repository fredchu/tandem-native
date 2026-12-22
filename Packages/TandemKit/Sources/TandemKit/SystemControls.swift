#if os(iOS) || os(visionOS)
  import AVFoundation
  import MediaPlayer

  // 鎖定畫面、控制中心、耳機、來電。只轉達，判斷都在播放控制器。
  @MainActor final class SystemControls {
    struct Info {
      var id: String, number: Int?, title: String, source: String, chapter: String
      var duration: Double, elapsed: Double, rate: Double, playing: Bool
      var cover: URL?
    }
    private unowned let playback: PlaybackController
    private var notes = [NSObjectProtocol](), targets = [(MPRemoteCommand, Any)]()
    private var artwork: (key: [String], image: MPMediaItemArtwork)?

    init(_ playback: PlaybackController) {
      self.playback = playback
      // 長時間口語內容，跟系統的 Podcast 走同一個輸出。這個設定不能再帶其他選項。
      try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
      on(AVAudioSession.interruptionNotification) { playback, info in
        let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
        let options = AVAudioSession.InterruptionOptions(
          rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        switch type {
        case .began: playback.interruptionBegan()
        case .ended: playback.interruptionEnded(shouldResume: options.contains(.shouldResume))
        default: break
        }
      }
      // 耳機拔掉、藍牙斷線：停下來，不要從喇叭放出來。
      on(AVAudioSession.routeChangeNotification) { playback, info in
        let reason = (info[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
        if reason == .oldDeviceUnavailable { playback.outputGone() }
      }
      let center = MPRemoteCommandCenter.shared()
      add(center.playCommand) { p, _ in p.toggle(to: true) }
      add(center.pauseCommand) { p, _ in p.toggle(to: false) }
      add(center.togglePlayPauseCommand) { p, _ in p.toggle() }
      center.skipForwardCommand.preferredIntervals = [30]
      center.skipBackwardCommand.preferredIntervals = [15]
      add(center.skipForwardCommand) { p, _ in p.skip(30) }
      add(center.skipBackwardCommand) { p, _ in p.skip(-15) }
      // 耳機按兩下、三下送的是下一首、上一首。
      add(center.nextTrackCommand) { p, _ in p.skip(30) }
      add(center.previousTrackCommand) { p, _ in p.skip(-15) }
      add(center.changePlaybackPositionCommand) { p, event in
        if let e = event as? MPChangePlaybackPositionCommandEvent { p.seek(e.positionTime) }
      }
      center.changePlaybackRateCommand.supportedPlaybackRates = PlaybackController.rates.map { NSNumber(value: $0) }
      add(center.changePlaybackRateCommand) { p, event in
        if let e = event as? MPChangePlaybackRateCommandEvent { p.rate = Double(e.playbackRate) }
      }
    }
    isolated deinit {
      notes.forEach(NotificationCenter.default.removeObserver)
      targets.forEach { $0.removeTarget($1) }
    }
    private func on(_ name: Notification.Name, _ act: @escaping @MainActor (PlaybackController, [AnyHashable: Any]) -> Void) {
      notes.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak playback] note in
          nonisolated(unsafe) let info = note.userInfo ?? [:]
          MainActor.assumeIsolated { if let playback { act(playback, info) } }
        })
    }
    private func add(_ command: MPRemoteCommand, _ act: @escaping @MainActor (PlaybackController, MPRemoteCommandEvent) -> Void) {
      let target = command.addTarget { [weak playback] event in
        guard let playback, playback.itemID != nil else { return .noActionableNowPlayingItem }
        act(playback, event)
        return .success
      }
      targets.append((command, target))
    }

    func activate() { try? AVAudioSession.sharedInstance().setActive(true) }
    func show(_ info: Info?) {
      guard let info else {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return
      }
      var now: [String: Any] = [
        MPMediaItemPropertyTitle: info.title, MPMediaItemPropertyArtist: info.source,
        MPMediaItemPropertyPlaybackDuration: info.duration,
        MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsed,
        MPNowPlayingInfoPropertyPlaybackRate: info.playing ? info.rate : 0,
        // 要跟目前速度一致，不然加速播放時藍牙耳機按不了暫停。
        MPNowPlayingInfoPropertyDefaultPlaybackRate: info.rate,
      ]
      if info.chapter != info.title { now[MPMediaItemPropertyAlbumTitle] = info.chapter }
      let key = [info.id, info.title, info.cover?.path ?? ""]
      if artwork?.key != key {
        let image = info.cover.flatMap { UIImage(contentsOfFile: $0.path) }
          ?? TapeArtwork.draw(id: info.id, number: info.number, title: info.title)
        // 系統會在別的執行緒要圖。
        artwork = (key, MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image })
      }
      now[MPMediaItemPropertyArtwork] = artwork?.image
      MPNowPlayingInfoCenter.default().nowPlayingInfo = now
    }
  }
#endif

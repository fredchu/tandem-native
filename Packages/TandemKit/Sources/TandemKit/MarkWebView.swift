import WebKit

@MainActor final class MarkWebView: WKWebView {
  var selection: ReaderSelection?
  weak var readerSession: ReaderSession?

  // kept：選單打開時選的字。按下選單那一刻選取可能已經被清掉
  func choose(_ action: SelectionAction, kept: ReaderSelection? = nil) {
    guard let selection = selection ?? kept else { return }
    self.selection = nil
    evaluateJavaScript("getSelection()?.removeAllRanges()")
    readerSession?.onSelection?(selection, action)
  }

  #if os(iOS)
  // 打開就先拿焦點，系統會趁這時把鍵盤載好。等長按時才載會卡住畫面，
  // 字還沒選好手指就放開，第一次的選單便不出來（iOS 26.3、27.2 實測）。
  // 上面蓋著視窗時不搶，可能正在寫備註。
  func takeFocus() {
    guard readerSession?.isReady == true, let window, window.rootViewController?.presentedViewController == nil else { return }
    becomeFirstResponder()
  }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    takeFocus()
  }
  #endif

  #if os(iOS) || os(visionOS)
  override func buildMenu(with builder: any UIMenuBuilder) {
    super.buildMenu(with: builder)
    guard let kept = selection, builder.menu(for: .standardEdit) != nil else { return }
    let highlight = UIAction(title: "畫線") { [weak self] _ in self?.choose(.highlight, kept: kept) }
    let note = UIAction(title: "寫備註") { [weak self] _ in self?.choose(.note, kept: kept) }
    builder.insertSibling(UIMenu(options: .displayInline, children: [highlight, note]),
      beforeMenu: .standardEdit)
  }
  #endif
}

extension ReaderSession {
  func receiveMark(_ message: [String: Any]) {
    if let ch = message["alignedChapter"] as? Int, let starts = message["starts"] as? [String: Int] {
      for mark in store?.marksForPage(item.id) ?? [] where mark.ch == ch && mark.alignmentSource != nil {
        placements[mark.id] = starts[mark.id]
      }
    }
    if let value = message["selection"], let view = webView as? MarkWebView {
      view.selection = (value as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        .flatMap { try? JSONDecoder().decode(ReaderSelection.self, from: $0) }
    }
    if let id = message["mark"] as? String,
      let mark = store?.marks(for: item.id).first(where: { $0.id == id }) {
      onMarkTap?(mark)
    }
  }

  func paintMarks() {
    guard isReady, let store else { return }
    call("reader.setMarks(marks)", ["marks": json(store.marksForPage(item.id))])
  }

  public func go(mark: ReaderMark) {
    guard mark.item == item.id, !mark.unresolved, chapters.indices.contains(mark.ch) else { return }
    ask("await reader.jump(n, {off:start})", ["n": mark.ch, "start": mark.start])
  }
}

import TandemKit
import UIKit

final class AudioAppDelegate: NSObject, UIApplicationDelegate {
    weak var store: LibraryStore?

    // 第一個畫面開始搭之前把書櫃放好，畫面一出來就有清單；最多等 0.3 秒
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        store?.finishEarly()
        return true
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard let store else { completionHandler(); return }
        store.handleAudioEvents(identifier, completion: completionHandler)
    }
}

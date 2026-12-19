import TandemKit
import UIKit

final class AudioAppDelegate: NSObject, UIApplicationDelegate {
    weak var store: LibraryStore?

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard let store else { completionHandler(); return }
        store.handleAudioEvents(identifier, completion: completionHandler)
    }
}

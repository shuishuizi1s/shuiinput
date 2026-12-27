import SwiftUI
import ShuiShuiLogic
import ShuiShuiRimeEngine

private final class NotificationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void) {
        Task { @MainActor in
            await ClipboardHub.shared.receiveCloudNotice()
            completion(.newData)
        }
    }
}

@main
struct ShuiShuiInputApp: App {
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var notifications
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

import UIKit
import UserNotifications

/// Registers for push, and handles the "Leaving" / "Next train" buttons on the alert.
final class PushManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PushManager()

    static let leaveCategory = "LEAVE"
    static let leavingAction = "LEAVING"
    static let nextTrainAction = "NEXT_TRAIN"

    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let leaving = UNNotificationAction(identifier: Self.leavingAction, title: "Leaving", options: [])
        let next = UNNotificationAction(identifier: Self.nextTrainAction, title: "Next train", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.leaveCategory, actions: [leaving, next], intentIdentifiers: [],
                                   options: []),
            UNNotificationCategory(identifier: "INFO", actions: [], intentIdentifiers: [], options: []),
        ])
    }

    /// Re-registers silently if notifications were already allowed (never shows the prompt).
    func registerIfAllowed() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
            DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func requestAuthorizationAndRegister() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func didRegister(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        #if DEBUG
        let env = "sandbox"
        #else
        let env = "production"
        #endif
        Task { try? await APIClient.shared.registerDevice(apnsToken: hex, environment: env) }
    }

    // Show alerts even when the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        Task { @MainActor in await AppState.shared.refreshTrips() }
        return [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let tripId = info["trip_id"] as? Int else { return }
        switch response.actionIdentifier {
        case Self.leavingAction:
            try? await APIClient.shared.tripAction(tripId, "leaving")
            WalkTracker.shared.markLeftHome()
        case Self.nextTrainAction:
            try? await APIClient.shared.tripAction(tripId, "next-train")
        default:
            break
        }
        await AppState.shared.refreshTrips()
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PushManager.shared.configure()
        // Navigation titles and bar buttons in the app font too.
        let nav = UINavigationBarAppearance()
        nav.configureWithTransparentBackground()
        nav.titleTextAttributes = [.font: AppFont.uiFont(17, .semibold), .foregroundColor: UIColor(red: 0.153, green: 0.278, blue: 0.788, alpha: 1)]
        nav.largeTitleTextAttributes = [.font: AppFont.uiFont(34, .heavy), .foregroundColor: UIColor(red: 0.153, green: 0.278, blue: 0.788, alpha: 1)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UIBarButtonItem.appearance().setTitleTextAttributes([.font: AppFont.uiFont(17, .medium)], for: .normal)
        WalkTracker.shared.activate()
        if APIClient.shared.token != nil {
            PushManager.shared.registerIfAllowed()
            LiveActivityManager.shared.start()
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushManager.shared.didRegister(deviceToken: deviceToken)
    }

    /// Silent push from the server: new calendar events at addresses we haven't looked up yet.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any])
        async -> UIBackgroundFetchResult {
        guard let kind = userInfo["kind"] as? String, APIClient.shared.token != nil else { return .noData }
        switch kind {
        case "sync_calendar":
            // The server asks for fresh calendar events (every ~20 min, and before a trip).
            if await MainActor.run(body: { AppState.shared.me == nil }) { await AppState.shared.refreshAll() }
            let sent = await CalendarSync.shared.sync()
            await AppState.shared.afterCalendarSync()
            return sent ? .newData : .noData
        case "find_places":
            await CalendarSync.shared.sync()
            await AppState.shared.refreshTrips()
            await AppState.shared.findUnknownPlaces()
            return .newData
        default:
            return .noData
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Push registration failed: \(error.localizedDescription)")
    }
}

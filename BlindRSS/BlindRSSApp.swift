// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import BackgroundTasks
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// Taps on article notifications (#20): the article id rides in the
/// notification's userInfo. It is stashed for a cold launch (ContentView
/// consumes the stash once the library is ready) and also handed to
/// AppNavigator, the existing Siri and Spotlight open path, when the
/// app is already running.
final class BlindRSSNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let articleID = response.notification.request.content.userInfo["articleID"] as? String,
           !articleID.isEmpty {
            PendingArticleRouter.stash(articleID: articleID)
            Task { @MainActor in
                AppNavigator.shared.articleIDToOpen = articleID
            }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

@main
struct BlindRSSApp: App {
    @UIApplicationDelegateAdaptor(BlindRSSNotificationDelegate.self) private var appDelegate
    @State private var player = AudioPlayer()

    init() {
        // Ask Your Library's time-window fetch needs the shared
        // SwiftData container, which only this target compiles.
        MainActor.assumeIsolated { AppleIntelligence.installRecentItemsProvider() }
        // Google Cast discovery starts with the app (default media
        // receiver; no owner application id — see CastService).
        CastService.setup()
        CastService.player = player
    }
    @Environment(\.scenePhase) private var scenePhase
    private let container = LibraryContainer.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(player)
        }
        .modelContainer(container)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { BackgroundRefresh.schedule() }
        }
        .backgroundTask(.appRefresh(BackgroundRefresh.identifier)) {
            BackgroundRefresh.schedule()
            await BackgroundRefresh.run(container: container)
        }
    }
}

/// The one library store, shared by the window, background refresh, and
/// Siri and Shortcuts intents (which run without the window).
enum LibraryContainer {
    static let shared: ModelContainer = {
        do {
            return try ModelContainer(for: Feed.self, Article.self, Category.self,
                                      Chapter.self, PlaybackState.self, DeletedArticle.self,
                                      SmartFolder.self, FilterRule.self, SavedSearch.self)
        } catch {
            fatalError("The library could not be opened: \(error)")
        }
    }()
}

/// Requests from outside the window (Siri, Spotlight, visual
/// intelligence) that the window carries out.
@MainActor
@Observable
final class AppNavigator {
    static let shared = AppNavigator()
    /// Set by OpenArticleIntent; ContentView opens the article and clears it.
    var articleIDToOpen: String?
    /// Set by SearchArticlesIntent; ContentView opens All Articles and
    /// ArticleListView takes the term into its search field.
    var searchText: String?
}

/// Refresh while the app is closed (iOS Background App Refresh). iOS picks
/// the moment: never sooner than the chosen interval, often later, and not
/// at all when Background App Refresh is off in Settings.
enum BackgroundRefresh {
    static let identifier = "org.serrebidev.BlindRSS.refresh"

    static func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        let interval = UserDefaults.standard.object(forKey: "refreshInterval") as? Double
            ?? LibraryStore.defaultRefreshInterval
        guard interval > 0 else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    static func run(container: ModelContainer) async {
        let context = container.mainContext
        let feeds = (try? context.fetch(FetchDescriptor<Feed>())) ?? []
        if !feeds.isEmpty {
            // New articles raise a notification when that setting is on.
            await LibraryStore().refreshAll(feeds: feeds, in: context, quiet: true)
        }
        // Opt-in YouTube subscription sync (#4), same 15-minute bound.
        // Runs even with an empty library so periodic sync can
        // bootstrap one (audit 3300 finding 5); syncIfDue checks
        // enabled, signed in, and due itself.
        await YouTubeLibrarySync.syncIfDue(in: context)
        await SpotlightIndex.update()
    }
}

import Foundation
import Sparkle

@MainActor
final class AppUpdateManager: ObservableObject {
    static let shared = AppUpdateManager()

    static let publicKeyPlaceholder = "REPLACE_WITH_GENERATED_SPARKLE_PUBLIC_ED_KEY"
    private static let debugCheckOnLaunchArgument = "-lokalbot-check-for-updates-on-launch"

    private let updaterController: SPUStandardUpdaterController
    private(set) var isStarted = false

    private init() {
        updaterController = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    }

    nonisolated static var currentVersionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    var automaticallyChecksForUpdates: Bool {
        get { updaterController.updater.automaticallyChecksForUpdates }
        set {
            objectWillChange.send()
            updaterController.updater.automaticallyChecksForUpdates = newValue
        }
    }

    func start() {
        guard !isStarted else { return }
        guard Self.isUpdaterEnabledForThisBuild else {
            lokalbotLog("Sparkle disabled for dev build."); return
        }
        guard hasUsableConfiguration else {
            lokalbotLog("Sparkle not started: updater config incomplete (see RELEASING.md).")
            return
        }
        updaterController.startUpdater()
        isStarted = true
        lokalbotLog("Sparkle updater started.")
        if automaticallyChecksForUpdates {
            updaterController.updater.checkForUpdatesInBackground()
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains(Self.debugCheckOnLaunchArgument) {
            checkForUpdates()
        }
        #endif
    }

    func checkForUpdates() {
        guard isStarted else {
            lokalbotLog("Ignoring manual update check; updater not started.")
            return
        }
        updaterController.checkForUpdates(nil)
    }

    private static var isUpdaterEnabledForThisBuild: Bool {
        #if LOKALBOT_DEV
        false
        #else
        true
        #endif
    }

    private var hasUsableConfiguration: Bool {
        guard Self.isUsableConfiguration(
            feed: configuredString("SUFeedURL"),
            publicKey: configuredString("SUPublicEDKey")) else {
            lokalbotLog("Sparkle: updater feed or public key is missing, invalid, or not pinned to this build's repository.")
            return false
        }
        return true
    }

    static func isUsableConfiguration(feed: String?, publicKey: String?) -> Bool {
        guard let feed, let components = URLComponents(string: feed),
              components.scheme == "https", components.host == "github.com",
              components.port == nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.range(
                of: #"^/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases/latest/download/appcast\.xml$"#,
                options: .regularExpression) != nil,
              let publicKey, publicKey != publicKeyPlaceholder,
              let keyBytes = Data(base64Encoded: publicKey), keyBytes.count == 32 else {
            return false
        }
        return true
    }

    private func configuredString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

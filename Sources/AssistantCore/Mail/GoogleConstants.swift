import Foundation

public enum GoogleConstants {
    public static let clientID = "761372722716-ava4hdn3k56d38j1n7q27eogsr97c4fv.apps.googleusercontent.com"  // public by design
    public static let secretService = "Sabai-Google-OAuth"
    public static let tokenService = "Sabai-Google-Token"
    public static let actService = "Sabai-Google-Act"
    public static let authURL = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenURL = "https://oauth2.googleapis.com/token"
    public static let gmailBase = "https://gmail.googleapis.com/gmail/v1/users/me/"
    public static let loginTimeout: TimeInterval = 300
    /// gmail.metadata was dropped: tokens saved with it are refused.
    public static let scopes = [
        "readonly": "https://www.googleapis.com/auth/gmail.readonly",
        "act": "https://www.googleapis.com/auth/gmail.compose https://www.googleapis.com/auth/calendar.events.owned",
    ]
    public static let notices = [
        "readonly": "Sabai reads your mail to find payments, trial endings and price changes. While Sabai is open, it checks for new mail every 30 minutes (and sends alerts if you turn them on) and builds the morning briefing. It also writes the summaries you ask for. It never changes or deletes mail.",
        "act": "Sabai saves only the reply drafts you ask for and approve to your Gmail drafts (it never sends them), and reads and adds events on your calendar. You can undo each one until you close its card.",
    ]
    public static let privacyNotice = "All processing happens on this Mac. Your mail, calendar and sign-in details never go to the developer's servers, and tokens are stored in the Keychain. "
        + "If you connect an external AI, Sabai asks every time before sending any Google data to it. Details: https://sabainow.com/privacy"
    public static let relogin = "This sign-in uses the old subjects-only permission (gmail.metadata), which is no longer used. Sign in again:\n  ua-cli google login"

    /// UA_DATA_DIR or the default folder. Not created here.
    public static func defaultDataDir() -> URL {
        if let env = ProcessInfo.processInfo.environment["UA_DATA_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("UniversalAssistant", isDirectory: true)
    }
}

import Foundation
import Observation

/// The core's app-wide behavior preferences, as the settings bind them.
///
/// Once bound to the persistent store, every value reads the core's accepted
/// `AppPreferences` and every edit is an intent that sets the whole record,
/// filled from the read model; an edit the core refuses leaves the current
/// value in place. Before binding, and in previews and tests that never bind,
/// the store holds its own record.
@Observable
@MainActor
final class BrowserAppPreferenceStore {
    // MARK: - Static Variables

    static let shared = BrowserAppPreferenceStore()

    // MARK: - Variables

    private var browser: BrowserStore?
    /// The unbound record, and the bound fallback, the documented defaults,
    /// while the session has no record because the legacy import could not
    /// commit.
    private var detached: AppPreferences

    var preferences: AppPreferences {
        browser?.workspaceModel?.appPreferences ?? detached
    }

    var startupBehavior: StartupBehavior {
        get { preferences.startup }
        set { set { $0.startup = newValue } }
    }

    var checksSpelling: Bool {
        get { preferences.checksSpelling }
        set { set { $0.checksSpelling = newValue } }
    }

    var automaticallyEntersPictureInPicture: Bool {
        get { preferences.automaticallyEntersPictureInPicture }
        set { set { $0.automaticallyEntersPictureInPicture = newValue } }
    }

    var floatsVideoOnAppSwitch: Bool {
        get { preferences.floatsVideoOnAppSwitch }
        set { set { $0.floatsVideoOnAppSwitch = newValue } }
    }

    var floatsVideoOnDesktopSwitch: Bool {
        get { preferences.floatsVideoOnDesktopSwitch }
        set { set { $0.floatsVideoOnDesktopSwitch = newValue } }
    }

    /// Whether automatic Picture in Picture also floats a video playing
    /// without sound.
    var floatsMutedVideo: Bool {
        get { preferences.floatsMutedVideo }
        set { set { $0.floatsMutedVideo = newValue } }
    }

    /// Whether a window closes with its last open tab.
    var closesWindowWithLastTab: Bool {
        get { preferences.closesWindowWithLastTab }
        set { set { $0.closesWindowWithLastTab = newValue } }
    }

    /// Whether a link another app opens gets a Mini Window rather than a tab.
    var opensExternalLinksInMiniWindow: Bool {
        get { preferences.opensExternalLinksInMiniWindow }
        set { set { $0.opensExternalLinksInMiniWindow = newValue } }
    }

    var keepsLinksInSameEngine: Bool {
        get { preferences.keepsLinksInSameEngine }
        set { set { $0.keepsLinksInSameEngine = newValue } }
    }

    var redocksVideoOnFocus: Bool {
        get { preferences.redocksVideoOnFocus }
        set { set { $0.redocksVideoOnFocus = newValue } }
    }

    var automaticallyShowsDeveloperToolbar: Bool {
        get { preferences.automaticallyShowsDeveloperToolbar }
        set { set { $0.automaticallyShowsDeveloperToolbar = newValue } }
    }

    /// Where among the open tabs a new tab the person opens goes.
    var newTabPosition: NewTabPosition {
        get { preferences.newTabPosition }
        set { set { $0.newTabPosition = newValue } }
    }

    /// Whether quitting from the keyboard or the Quit menu item asks first.
    var confirmsQuit: Bool {
        get { preferences.confirmsQuit }
        set { set { $0.confirmsQuit = newValue } }
    }

    /// How the command palette ranks and arranges what it offers.
    var palette: PalettePreferences {
        get { preferences.palette }
        set { set { $0.palette = newValue } }
    }

    // MARK: - Initializers

    init(preferences: AppPreferences = .default) {
        detached = preferences
    }

    // MARK: - Actions - Binding

    /// Binds the projection to the persistent store and, the first time a
    /// session has no record, installs the defaults for its tab layout.
    func bind(to browser: BrowserStore, initialNewTabPosition: NewTabPosition = AppPreferences.default.newTabPosition) {
        detached = .default
        self.browser = browser
        guard browser.workspaceModel?.appPreferences == nil else { return }
        var defaults = AppPreferences.default
        defaults.newTabPosition = initialNewTabPosition
        browser.sendAppPreferences(SetAppPreferences(workspaceID: browser.family.workspaceID, preferences: defaults))
    }

    // MARK: - Actions - Commands

    /// Applies `edit` to the unbound value, or sends the record it makes of
    /// the current one to the core.
    private func set(_ edit: (inout AppPreferences) -> Void) {
        guard let browser else {
            edit(&detached)
            return
        }
        var next = preferences
        edit(&next)
        browser.sendAppPreferences(SetAppPreferences(workspaceID: browser.family.workspaceID, preferences: next))
    }
}

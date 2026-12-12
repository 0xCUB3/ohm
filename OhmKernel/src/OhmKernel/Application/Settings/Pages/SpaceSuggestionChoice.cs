using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Whether a Space suggests searches, as its menu offers it, the Mac's
/// `BrowserSpaceSuggestionChoice`: as the device's default does, which it
/// then follows and names, or on or off of its own.
internal sealed class SpaceSuggestionChoice {
    #region Static Variables

    public static readonly SpaceSuggestionChoice FollowsDefault = new(enabled: null,
        title: search => search.SuggestionsEnabled ? SettingsLabel.DefaultOn : SettingsLabel.DefaultOff);

    public static readonly SpaceSuggestionChoice On = new(enabled: true, title: _ => SettingsLabel.On);

    public static readonly SpaceSuggestionChoice Off = new(enabled: false, title: _ => SettingsLabel.Off);

    /// Every choice, in the order the menu offers them.
    public static IReadOnlyList<SpaceSuggestionChoice> All { get; } = [FollowsDefault, On, Off];

    #endregion

    #region Variables

    /// The Space's own choice, or null to follow the default.
    internal bool? Enabled { get; }

    private readonly Func<SearchCatalog, SettingsLabel> title;

    #endregion

    #region Constructors

    private SpaceSuggestionChoice(bool? enabled, Func<SearchCatalog, SettingsLabel> title) {
        Enabled = enabled;
        this.title = title;
    }

    #endregion

    #region Actions - Presentation

    /// What the menu calls the choice on a device with `search`, naming what
    /// the default does now.
    internal SettingsText Title(SearchCatalog search) => new SettingsLabelText(title(search));

    #endregion
}

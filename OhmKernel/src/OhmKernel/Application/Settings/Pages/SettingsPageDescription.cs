using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A Settings page as the core describes it: its groups of rows, in order.
/// Each page is a class of its own that lists its groups; this answers any of
/// them alike, and names no page.
internal abstract class SettingsPageDescription {
    #region Variables

    private readonly IReadOnlyList<SettingsSectionDescription> sections;

    #endregion

    #region Constructors

    protected SettingsPageDescription(IReadOnlyList<SettingsSectionDescription> sections) {
        this.sections = sections;
    }

    #endregion

    #region Actions - Answering

    /// The page's groups as `context` shows them, leaving out those it does
    /// not offer.
    internal IReadOnlyList<SettingsPageSection> Offered(SettingsPageContext context) =>
        [.. sections.Select(section => section.Section(context)).OfType<SettingsPageSection>()];

    #endregion
}

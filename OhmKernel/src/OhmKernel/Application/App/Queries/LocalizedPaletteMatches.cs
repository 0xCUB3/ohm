using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Ranks a palette using localized text for the commands and Settings destinations it can offer.
public sealed record LocalizedPaletteMatches(PaletteMatches Match, PaletteTextAliases Aliases) : Query<PaletteFrame> {
    #region Variables

    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override PaletteFrame Answer(OhmApp app) => Match.Answer(app, Aliases);

    #endregion
}

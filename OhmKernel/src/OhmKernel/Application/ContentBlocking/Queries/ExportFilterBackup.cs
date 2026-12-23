using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Everything the person chose for ad blocking, as a file `ImportFilterBackup`
/// reads back.
public sealed record ExportFilterBackup : Query<string> {
    #region Actions - Answering

    /// Read outside the core's lock, since the person's lists run to megabytes.
    internal override bool AnsweredUnderLock => false;

    internal override string Answer(OhmApp app) {
        var chosen = app.Device.FilterChoices;
        return new FilterBackup(chosen.BlocksContent, chosen.Choices,
            [.. chosen.CustomLists.Select(list => (list, list.Url is null ? app.Filters.Text(list.Id) : null))],
            chosen.CustomFilters, chosen.Schedule, [.. app.Device.KeptBlockingSites.Select(site => site.Origin).Distinct()], chosen.Scopes, chosen.HeldLists).Encoded();
    }

    #endregion
}

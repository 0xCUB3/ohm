using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Replaces everything the person chose for ad blocking with what the backup
/// `Text` holds; `SpaceId` is where its sites are turned off from. Refused, and
/// nothing changed, for a file that is no backup, or that holds more than the
/// core keeps.
[MessageLimit(MessageLimitAttribute.SessionBytes)]
public sealed record ImportFilterBackup(Guid SpaceId, string Text) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OhmApp app) => app.ImportFilterBackup(SpaceId, FilterBackup.Decoded(Text));

    #endregion
}

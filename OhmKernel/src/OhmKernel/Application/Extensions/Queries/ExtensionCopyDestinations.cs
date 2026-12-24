using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The Spaces a copy of the extension `ExtensionId` of Space `SpaceId` may go
/// to: one for each other profile, a
/// group's primary standing for the group, each within reach and without the
/// extension already.
public sealed record ExtensionCopyDestinations(Guid SpaceId, string ExtensionId)
    : Query<ExtensionCopyDestinationList> {
    #region Actions - Answering

    /// Refused as `Extensions.Reachable` refuses the Space.
    internal override ExtensionCopyDestinationList Answer(OhmApp app) {
        return app.Extensions.Destinations(app.Extensions.Reachable(SpaceId).Space, ExtensionId);
    }

    #endregion
}

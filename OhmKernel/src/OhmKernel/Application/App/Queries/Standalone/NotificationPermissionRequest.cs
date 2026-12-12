using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// What a page's request to post notifications leads to, given the saved
/// decision for its site and whether a person's gesture started it.
public sealed record NotificationPermissionRequest(SitePermissionDecision Decision, bool HasUserActivation)
    : StandaloneQuery<NotificationRequestAnswer> {
    #region Actions - Answering

    internal override NotificationRequestAnswer Answer(StandaloneContext context) =>
        new(HostedNotificationRequestAction.For(Decision, HasUserActivation));

    #endregion
}

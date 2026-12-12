using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// A row that opens another Settings page: the destination `destination`
/// names, offered wherever this device and its engines offer that destination
/// (and `offered` says, where one is given).
internal sealed class DestinationRowDescription : SettingsRowDescription {
    #region Variables

    private readonly Func<SettingsDestination> destination;

    #endregion

    #region Constructors

    internal DestinationRowDescription(SettingsItem item, Func<SettingsDestination> destination,
        Func<SettingsPageContext, bool>? offered = null, Func<SettingsPageContext, bool>? enabled = null)
        : base(item,
            context => destination().IsOffered(context.Platform, context.Offers, context.HasNativeLoginDevelopment)
                && (offered?.Invoke(context) ?? true),
            enabled) {
        this.destination = destination;
    }

    #endregion

    #region Actions - Answering

    protected override SettingsControl Control(SettingsPageContext context) => new SettingsDestinationControl(destination());

    #endregion
}

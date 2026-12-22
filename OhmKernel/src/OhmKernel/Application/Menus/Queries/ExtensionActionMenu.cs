using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The menu of an extension's toolbar action in the window `WindowId`, as
/// Windows lays it out; the Mac builds its own. Whether the window can open
/// its side panel (`OffersSidePanel`) is the platform's to say. A locked Space
/// answers no rows.
public sealed record ExtensionActionMenu(Guid WindowId, Guid SpaceId, string ExtensionId, bool OffersSidePanel = false) : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) {
        if (ExtensionMenuSubject.Of(app, WindowId, SpaceId, ExtensionId) is not { } subject) return new([]);
        var menu = new MenuBuilder();
        if (OffersSidePanel) menu.Add(ExtensionMenuAction.OpenSidePanel.Row(subject)).Separator();
        menu.Add(ExtensionMenuAction.ExtensionSettings.Row(subject))
            .Add((subject.Record is { Pinned: true } ? ExtensionMenuAction.UnpinFromToolbar : ExtensionMenuAction.PinToToolbar).Row(subject))
            .Add(ExtensionMenuAction.DisableExtension.Row(subject))
            .Add(ExtensionMenuAction.EnableExtension.Row(subject));
        return menu.Separator()
            .Add(ExtensionMenuAction.ManageExtension.Row(subject))
            .Add(ExtensionMenuAction.ManageExtensions.Row(subject))
            .Add(ExtensionMenuAction.ViewOnChromeWebStore.Row(subject))
            .Separator()
            .Add(ExtensionMenuAction.RemoveExtension.Row(subject))
            .Build();
    }

    #endregion
}

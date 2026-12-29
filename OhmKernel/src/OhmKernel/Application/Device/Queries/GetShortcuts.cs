using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Every offered command's shortcut binding and whether any shortcut is customized.
public sealed record GetShortcuts : Query<ShortcutBindings> {
    #region Actions - Answering

    internal override ShortcutBindings Answer(OhmApp app) {
        var offered = Engines.OfferedCommands(app.RegisteredEngines(), app.Device.Platform);
        return app.Device.ShortcutBindings(offered);
    }

    #endregion
}

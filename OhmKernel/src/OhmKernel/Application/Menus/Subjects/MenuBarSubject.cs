using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What the menu bar's own rows act on: the window in front and the page it
/// shows, as the commands read them, which none but those rows change.
internal sealed class MenuBarSubject {
    #region Variables

    /// The app the rows act in.
    internal OhmApp App { get; }

    /// The window and page in front, as the platform names them.
    internal CommandContext Context { get; }

    /// The commands as they read the window and page in front.
    internal CommandExecution Commands { get; }

    #endregion

    #region Constructors

    /// The menu bar's rows over `context`. Reading them publishes nothing, so
    /// the commands read through a feed no turn publishes.
    internal MenuBarSubject(OhmApp app, CommandContext context) {
        App = app;
        Context = context;
        Commands = CommandExecution.Create(app, context, new ChangeFeed());
    }

    #endregion

    #region Actions - Reading

    /// Whether the device offers `command`, by its platform and the engines
    /// registered.
    internal bool Offers(ShortcutCommand command) =>
        command.IsOffered(App.Device.Platform, App.RegisteredEngines().Offered.Contains);

    #endregion
}

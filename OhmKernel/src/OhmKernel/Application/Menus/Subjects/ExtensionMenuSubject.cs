using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What an extension's toolbar menu acts on: an extension the engine of
/// `Engine` installed in an unlocked Space's profile, as the window that asked
/// shows the Space, with what the core knows of it.
internal sealed class ExtensionMenuSubject {
    #region Variables

    /// The Space whose profile holds the extension.
    internal MenuSpace Scope { get; }

    /// The window that asked.
    internal Guid WindowId { get; }

    /// The engine that runs the extension.
    internal EngineKind Engine { get; }

    /// The extension.
    internal string ExtensionId { get; }

    /// The extension as its engine last listed it, or null before it did.
    internal InstalledExtension? Record { get; }

    /// Whether the Space's extensions may change now: a private window's and
    /// a locked Space's never do, as `CanChangeExtensions` answers.
    internal bool MayChange { get; }

    internal Guid SpaceId => Scope.Space.Id;

    /// Whether the person may change the extension, which one a policy
    /// installed is not.
    internal bool Changes => MayChange && (Record?.Changeable ?? true);

    #endregion

    #region Constructors

    private ExtensionMenuSubject(MenuSpace scope, Guid windowId, EngineKind engine, string extensionId, InstalledExtension? record,
        bool mayChange) {
        Scope = scope;
        WindowId = windowId;
        Engine = engine;
        ExtensionId = extensionId;
        Record = record;
        MayChange = mayChange;
    }

    #endregion

    #region Actions - Reading

    /// The extension `extensionId` of the engine `engine` in the unlocked
    /// Space `spaceId` the window `windowId` shows, or null when the window or
    /// Space is gone or the Space is locked.
    internal static ExtensionMenuSubject? Of(OhmApp app, Guid? windowId, Guid spaceId, EngineKind engine, string extensionId) {
        if (windowId is not { } id || app.Device.OpenWindow(id) is not { } window
            || MenuSpace.Unlocked(app, window.WorkspaceId, id, spaceId) is not { } scope) {
            return null;
        }
        var record = app.Engines.Registered(engine) is { } registered
            ? app.Extensions.Listed(registered, scope.Space.ProfileId)?.FirstOrDefault(extension => extension.Id == extensionId)
            : null;
        return new(scope, id, engine, extensionId, record, app.Extensions.Refusal(spaceId, engine) is null);
    }

    #endregion
}

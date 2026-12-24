using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Install `InstallId` has its package, which the engine keeps until the core
/// ends the install. `Package` is the file it leaves for the other engines to
/// install the extension from, where it leaves one.
public sealed record ExtensionDownloaded(Guid InstallId, string? Package = null) : ExtensionEvent {
    #region Actions - Extensions

    /// The package goes into the install's first Space.
    internal override void Apply(Extensions extensions, Engine engine, ChangeFeed changes, Action<Engine, EngineCommand> issue) {
        if (extensions.Running(InstallId, engine) is not { HasPackage: false } install) return;
        extensions.Downloaded(install, Package);
        extensions.Advance(install, changes, issue);
    }

    #endregion
}

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A row `Action` of the platform's standard menus, chosen from the
/// application menu of a platform without a menu bar, which only that
/// platform performs.
public sealed record StandardMenuChoice(StandardMenuAction Action) : MenuChoice {
    #region Actions - Choosing

    /// Asks the window that chose the row to do what it asks, on a platform
    /// whose application menu offers it.
    internal override void Perform(MenuTurn turn) {
        if (!turn.App.Device.Platform.SupportsMenuBar) turn.Request(new PerformStandardMenuAction(Action));
    }

    #endregion
}

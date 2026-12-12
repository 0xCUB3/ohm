using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A change to how Ohm looks on this device, or the appearance an installed
/// release kept for it. The device store keeps it and never syncs it.
public abstract record DeviceAppearanceIntent : Intent {
    #region Abstract Methods

    /// Runs the intent on the device, publishing what it changed to the
    /// turn's changes.
    internal abstract void Apply(Device device, DeviceTurn turn);

    #endregion

    #region Actions - Routing

    internal sealed override IReadOnlyList<Change> Route(OhmApp app) =>
        app.Turn(changes => app.Device.Handle(this, app.DeviceTurn(changes)));

    #endregion
}

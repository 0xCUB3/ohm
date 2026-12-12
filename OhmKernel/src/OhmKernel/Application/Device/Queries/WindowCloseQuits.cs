using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Whether this open window is the device's last full browsing window.
/// Saved, private and borrowed windows count. Quick Windows host pages
/// without opening a device window.
public sealed record WindowCloseQuits(Guid WindowId) : Query<bool> {
    #region Actions - Answering

    internal override bool Answer(OhmApp app) {
        var device = app.Device;
        lock (device.Gate) return device.OpenWindows.Count == 1 && device.OpenWindows.ContainsKey(WindowId);
    }

    #endregion
}

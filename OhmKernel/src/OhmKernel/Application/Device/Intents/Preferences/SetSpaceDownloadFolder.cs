using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Changes only the folder the Space's downloads go to on this device.
public sealed record SetSpaceDownloadFolder(Guid SpaceId, DownloadFolder? Folder) : DevicePreferenceIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) => device.KeepDownloadFolder(SpaceId, Folder, turn.Changes);

    #endregion
}

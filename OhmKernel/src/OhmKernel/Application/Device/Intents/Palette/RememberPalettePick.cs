using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Records a palette operation after the host accepted it.
/// `Origin`: The Space and source from which the operation was picked.
/// `Text`: The typed text the person picked it for.
/// `Destination`: The destination that the ranker remembers.
/// `Address`: The picked address when the destination is a page.
public sealed record RememberPalettePick(PaletteOrigin Origin, string Text, PaletteDestination Destination, string? Address) : PaletteIntent {
    #region Actions - Remembering

    /// Checks the frozen window and Space, even when the host removed the tab or page.
    internal override void Apply(Device device, DeviceTurn turn) {
        device.PaletteSpace(Origin, allowsLocked: false);
        if (Destination.Kind == PaletteDestinationKind.Address && Destination != PaletteDestination.Address(Address))
            throw new Rejected(new PaletteSourceChanged(Origin.WindowId));
        Record(device, turn.Now);
    }

    /// Records for an origin the current turn has already checked.
    internal void Record(Device device, DateTimeOffset now) =>
        device.RememberPick(Origin.WindowId, Origin.SpaceId, Text, Destination, Address, now);

    #endregion
}

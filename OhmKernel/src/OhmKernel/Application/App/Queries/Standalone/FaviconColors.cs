using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The colors a favicon is seen in and the ring a pinned tab draws round it,
/// from the icon's pixels as the platform decoded them, `Width` by `Height`
/// straight-alpha RGBA bytes row by row, and the theme color its page
/// declares, if any. The platform samples an icon at most 64 pixels on a
/// side. It reads no state, so a host may ask it without an app.
public sealed record FaviconColors(byte[] RgbaPixels, int Width, int Height, TabIconAccent? SiteTheme)
    : StandaloneQuery<FaviconPalette> {
    #region Actions - Answering

    internal override FaviconPalette Answer(StandaloneContext context) => new FaviconArtwork(RgbaPixels, Width, Height).Palette(SiteTheme);

    #endregion
}

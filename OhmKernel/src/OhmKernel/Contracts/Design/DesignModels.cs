namespace OhmKernel.Contracts;

/// An sRGB color in whole 8-bit channels, from 0 through 255.
public sealed record DesignRgb(
    /// The red channel, from 0 through 255.
    int Red,
    /// The green channel, from 0 through 255.
    int Green,
    /// The blue channel, from 0 through 255.
    int Blue);

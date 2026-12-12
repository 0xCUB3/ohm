namespace OhmKernel.Contracts;

#region Queries

/// Branding as a Space keeps it once the core's range rules apply.
public sealed record NormalizedBranding(SpaceBranding Branding);

#endregion

#region Models - Ohms

/// A ohm's custom figure: a heraldic <see cref="Symbol"/>, or <see cref="Text"/> naming
/// a system symbol, an emoji or the letters of a monogram in its <see cref="Style"/>.
public sealed record OhmCharge(OhmChargeKind Kind, OhmSymbol? Symbol = null, string? Text = null,
    OhmMonogramStyle? Style = null);

#endregion


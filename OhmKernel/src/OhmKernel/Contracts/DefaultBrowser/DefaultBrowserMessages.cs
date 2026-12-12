namespace OhmKernel.Contracts;

/// What the default browser row shows, as `DefaultBrowserPresentation` answers it.
/// `Reading`: what the system says, with its words, symbol, tone and detail.
/// `Request`: the way to make Ohm the default the row offers, or null where none would help.
public sealed record DefaultBrowserDisplay(DefaultBrowserReading Reading, DefaultBrowserRequest? Request);

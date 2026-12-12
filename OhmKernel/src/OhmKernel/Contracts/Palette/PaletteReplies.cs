namespace OhmKernel.Contracts;

/// The provider strings in a bounded reply.
/// `Suggestions`: The strings in provider order.
public sealed record PaletteParsedSuggestions(IReadOnlyList<string> Suggestions);

/// Provider suggestions and the request that produced them.
/// `Address`: The exact address the host fetched.
/// `Suggestions`: The parsed strings from that reply.
public sealed record PaletteRemoteReply(string Address, IReadOnlyList<string> Suggestions);

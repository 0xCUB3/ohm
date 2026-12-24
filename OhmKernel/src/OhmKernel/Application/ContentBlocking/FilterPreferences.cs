using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What the person chose for filtering on this device: whether Ohm blocks,
/// the catalog lists turned on or off against what they start as, the lists
/// added, their own filters, how often the lists update and which stay as
/// they are, the websites each applies on, and whether copied links leave out their tracking.
internal sealed record FilterPreferences(bool BlocksContent, IReadOnlyDictionary<FilterList, bool> Choices,
    IReadOnlyList<CustomFilterList> CustomLists, string CustomFilters, bool CleansCopiedLinks,
    FilterUpdateSchedule Schedule, IReadOnlySet<Guid> HeldLists, IReadOnlyDictionary<Guid, FilterListScope> Scopes);

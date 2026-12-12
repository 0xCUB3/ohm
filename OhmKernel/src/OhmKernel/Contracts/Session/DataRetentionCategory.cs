namespace OhmKernel.Contracts;

/// The records a Space keeps for a limited time, each with its own retention,
/// as the Mac's `BrowserDataRetentionCategory` lists them: the words its
/// cleanup uses for them inside a sentence, how to read its retention from a
/// Space's `DataRetentionPreferences` and how to write it there. A category
/// travels as its index in `All`, so `All` is append-only.
public sealed class DataRetentionCategory {
    #region Static Variables

    public static readonly DataRetentionCategory History = new(name: "history", records: "history entries",
        reading: retention => retention.History, writing: (retention, kept) => retention with { History = kept });

    public static readonly DataRetentionCategory Archive = new(name: "archive", records: "archived tabs",
        reading: retention => retention.Archive, writing: (retention, kept) => retention with { Archive = kept });

    public static readonly DataRetentionCategory Downloads = new(name: "downloads", records: "download records",
        reading: retention => retention.Downloads, writing: (retention, kept) => retention with { Downloads = kept });

    /// Every category, in the order Settings lists them.
    public static IReadOnlyList<DataRetentionCategory> All { get; } = [History, Archive, Downloads];

    #endregion

    #region Variables

    public string Name { get; }

    /// The records the category's cleanup deletes, inside a sentence.
    [Localized]
    public string Records { get; }

    private readonly Func<DataRetentionPreferences, DataRetention> reading;
    private readonly Func<DataRetentionPreferences, DataRetention, DataRetentionPreferences> writing;

    #endregion

    #region Constructors

    private DataRetentionCategory(string name, string records, Func<DataRetentionPreferences, DataRetention> reading,
        Func<DataRetentionPreferences, DataRetention, DataRetentionPreferences> writing) {
        Name = name;
        Records = records;
        this.reading = reading;
        this.writing = writing;
    }

    #endregion

    #region Actions - Lookup

    public static DataRetentionCategory? Named(string? name) => All.FirstOrDefault(category => category.Name == name);

    #endregion

    #region Actions - Retention

    /// How long `retention` keeps the category's records.
    internal DataRetention Of(DataRetentionPreferences retention) => reading(retention);

    /// `retention` with the category's records kept for `kept`, and every
    /// other category as it was.
    internal DataRetentionPreferences Keeping(DataRetentionPreferences retention, DataRetention kept) => writing(retention, kept);

    #endregion
}

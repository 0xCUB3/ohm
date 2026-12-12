using OhmKernel.Application;
using OhmKernel.Contracts;

namespace OhmKernel.Tests.GeneratorFixtures;

#region Unrelated text union, visitor, and performer fixtures

/// A second fixed set of labels unrelated to menus, exercising plain,
/// counted, and named formats with translator comments.
public sealed class SettingsLabel {
    #region Static Variables

    public static readonly SettingsLabel General = new("general", "General", "Heading for general settings.");
    public static readonly SettingsLabel ItemsCount = new("itemsCount", "%lld items");
    public static readonly SettingsLabel SectionNamed = new("sectionNamed", "Settings for %@");

    public static IReadOnlyList<SettingsLabel> All { get; } = [General, ItemsCount, SectionNamed];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(AllowsFormat = true)]
    public string Heading { get; }

    public string? HeadingComment { get; }

    #endregion

    #region Constructors

    private SettingsLabel(string name, string heading, string? headingComment = null) {
        Name = name;
        Heading = heading;
        HeadingComment = headingComment;
    }

    #endregion
}

/// A fixed set with two localized properties where the primary is nullable and
/// falls back to the secondary.
public sealed class AlternateLabel {
    #region Static Variables

    public static readonly AlternateLabel Short = new("short", "Short", "Long Form");
    public static readonly AlternateLabel LongOnly = new("longOnly", null, "Long Only");

    public static IReadOnlyList<AlternateLabel> All { get; } = [Short, LongOnly];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string? ShortHeading { get; }

    [Localized]
    public string FullHeading { get; }

    #endregion

    #region Constructors

    private AlternateLabel(string name, string? shortHeading, string fullHeading) {
        Name = name;
        ShortHeading = shortHeading;
        FullHeading = fullHeading;
    }

    #endregion
}

/// A second, unrelated text-resolving union that declares itself via
/// `[ContractUnion(ResolvesToText = true)]` without naming menu types.
[ContractUnion(ResolvesToText = true)]
public abstract record SettingsHeading;

[LocalizedSource(nameof(AlternateLabel.ShortHeading), Fallback = nameof(AlternateLabel.FullHeading))]
public sealed record SettingsAlternateHeading(AlternateLabel Label) : SettingsHeading;

public sealed record SettingsCountHeading(SettingsLabel Label, int Count) : SettingsHeading;

public sealed record SettingsLiteralHeading(string Text) : SettingsHeading;

public sealed record SettingsNamedHeading(SettingsLabel Label, string Name) : SettingsHeading;

public sealed record SettingsPlainHeading(SettingsLabel Label) : SettingsHeading;

/// A visitor union whose members carry the second text-resolving union.
[ContractUnion(HasVisitor = true)]
public abstract record SettingsNode;

public sealed record SettingsEntry(SettingsHeading Heading) : SettingsNode;

public sealed record SettingsDivider() : SettingsNode;

/// A performer union for emitter tests.
[ContractUnion(HasPerformer = true, HasResponder = true)]
public abstract record SampleAction;

public sealed record RunAlpha(int Value) : SampleAction;

public sealed record RunBeta(string Label) : SampleAction;

/// A closed fixed set with both `[HasPerformer]` and `[HasVisitor]`.
[HasPerformer]
[HasVisitor]
public sealed class SampleFixedSlot {
    #region Static Variables

    public static readonly SampleFixedSlot FirstSlot = new("firstSlot");
    public static readonly SampleFixedSlot SecondSlot = new("secondSlot");

    public static IReadOnlyList<SampleFixedSlot> All { get; } = [FirstSlot, SecondSlot];

    #endregion

    #region Variables

    public string Name { get; }

    #endregion

    #region Constructors

    private SampleFixedSlot(string name) {
        Name = name;
    }

    #endregion
}

/// An open fixed set erroneously declaring `[HasVisitor]`, rejected on load.
[OpenSet]
[HasVisitor]
public sealed class OpenVisitorSet {
    #region Static Variables

    public static readonly OpenVisitorSet BuiltIn = new("builtIn");

    public static IReadOnlyList<OpenVisitorSet> All { get; } = [BuiltIn];

    #endregion

    #region Variables

    public string Name { get; }

    #endregion

    #region Constructors

    private OpenVisitorSet(string name) {
        Name = name;
    }

    #endregion
}

/// An open fixed set erroneously declaring `[HasPerformer]`, rejected on load.
[OpenSet]
[HasPerformer]
public sealed class OpenPerformerSet {
    #region Static Variables

    public static readonly OpenPerformerSet BuiltIn = new("builtIn");

    public static IReadOnlyList<OpenPerformerSet> All { get; } = [BuiltIn];

    #endregion

    #region Variables

    public string Name { get; }

    #endregion

    #region Constructors

    private OpenPerformerSet(string name) {
        Name = name;
    }

    #endregion
}

/// A fixed set exercising all six placeholder formats (`Plain`, `Count`,
/// `Text`, `TextPair`, `TextAndCount`, `CountAndText`) plus a nullable
/// localized property without fallback.
public sealed class RichLabel {
    #region Static Variables

    public static readonly RichLabel Today = new("today", "Today", "Today", "Heading for today.");
    public static readonly RichLabel PinTabs = new("pinTabs", "Pin %lld Tabs", "%lld days ago");
    public static readonly RichLabel UnlistedCount = new("unlistedCount", "%lld widgets", null);
    public static readonly RichLabel Remaining = new("remaining", "%@ remaining", "Item %@");
    public static readonly RichLabel BytesOfTotal = new("bytesOfTotal", "%@ of %@", null);
    public static readonly RichLabel MatchesOfTotal = new("matchesOfTotal", "%lld of %lld", null);
    public static readonly RichLabel HistoryVisits = new("historyVisits", "%@ · %lld visits", null);
    public static readonly RichLabel MoveCountTo = new("moveCountTo", "Move %lld to %@", null);

    public static IReadOnlyList<RichLabel> All { get; } = [
        Today,
        PinTabs,
        UnlistedCount,
        Remaining,
        BytesOfTotal,
        HistoryVisits,
        MoveCountTo,
        MatchesOfTotal
    ];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(AllowsFormat = true)]
    public string Text { get; }

    public string? TextComment { get; }

    [Localized(AllowsFormat = true)]
    public string? OptionalText { get; }

    #endregion

    #region Constructors

    private RichLabel(string name, string text, string? optionalText, string? textComment = null) {
        Name = name;
        Text = text;
        OptionalText = optionalText;
        TextComment = textComment;
    }

    #endregion
}

/// A text-resolving union exercising all eleven recognized shapes, including
/// recursive arguments, nullable sources without fallback, and all five style
/// fixed sets.
[ContractUnion(ResolvesToText = true)]
public abstract record RichText;

public sealed record RichLiteralText(string Text) : RichText;

[LocalizedSource(nameof(RichLabel.Text))]
public sealed record RichPlainText(RichLabel Label) : RichText;

[LocalizedSource(nameof(RichLabel.OptionalText))]
public sealed record RichNullablePlainText(RichLabel Label) : RichText;

[LocalizedSource(nameof(RichLabel.Text))]
public sealed record RichCountText(RichLabel Label, int Count) : RichText;

[LocalizedSource(nameof(RichLabel.OptionalText))]
public sealed record RichNullableCountText(RichLabel Label, int Count) : RichText;

[LocalizedSource(nameof(RichLabel.Text))]
public sealed record RichOneText(RichLabel Label, RichText Argument) : RichText;

[LocalizedSource(nameof(RichLabel.OptionalText))]
public sealed record RichNullableOneText(RichLabel Label, string Argument) : RichText;

[LocalizedSource(nameof(RichLabel.Text))]
public sealed record RichTwoText(RichLabel Label, RichText First, RichText Second) : RichText;

[LocalizedSource(nameof(RichLabel.Text))]
public sealed record RichTextAndCountText(RichLabel Label, RichText Argument, int Count) : RichText;

[LocalizedSource(nameof(RichLabel.Text))]
public sealed record RichCountAndTextText(RichLabel Label, int Count, string Argument) : RichText;

[LocalizedSource(nameof(RichLabel.Text))]
public sealed record RichCountPairText(RichLabel Label, int First, int Second) : RichText;

public sealed record RichDateText(DateTimeOffset Date, DateTextStyle Style) : RichText;

public sealed record RichByteSizeText(long Bytes, ByteSizeStyle Style) : RichText;

public sealed record RichDurationText(TimeSpan Duration, DurationTextStyle Style) : RichText;

public sealed record RichNumberText(double Value, NumberTextStyle Style) : RichText;

public sealed record RichJoinedText(TextJoinStyle Style, IReadOnlyList<RichText> Parts) : RichText;

public sealed record ReadRichTextReport() : Query<RichText> {
    #region Actions - Answering

    internal override RichText Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

public sealed record ReadMenuReport() : Query<MenuAnswer> {
    #region Actions - Answering

    internal override MenuAnswer Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

public sealed record BadPageTextRequest(Guid PageId) : PageRequest<RichText>;

#endregion

#region Rejected format fixtures

public sealed class TripleTextSet {
    #region Static Variables

    public static readonly TripleTextSet Bad = new("bad", "%@ %@ %@");
    public static IReadOnlyList<TripleTextSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private TripleTextSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class ThreeSlotMixedSet {
    #region Static Variables

    public static readonly ThreeSlotMixedSet Bad = new("bad", "%@ %@ %lld");
    public static IReadOnlyList<ThreeSlotMixedSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private ThreeSlotMixedSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class PositionalPlaceholderSet {
    #region Static Variables

    public static readonly PositionalPlaceholderSet Bad = new("bad", "%1$@ of %2$@");
    public static IReadOnlyList<PositionalPlaceholderSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private PositionalPlaceholderSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class UnknownPlaceholderSet {
    #region Static Variables

    public static readonly UnknownPlaceholderSet Bad = new("bad", "Value %s");
    public static IReadOnlyList<UnknownPlaceholderSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private UnknownPlaceholderSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class PlainWithCountPlaceholderSet {
    #region Static Variables

    public static readonly PlainWithCountPlaceholderSet Bad = new("bad", "Count %lld");
    public static IReadOnlyList<PlainWithCountPlaceholderSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private PlainWithCountPlaceholderSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class IsFormatMissingPlaceholderSet {
    #region Static Variables

    public static readonly IsFormatMissingPlaceholderSet Bad = new("bad", "No placeholder");
    public static IReadOnlyList<IsFormatMissingPlaceholderSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(IsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private IsFormatMissingPlaceholderSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class IsFormatWithTextPlaceholderSet {
    #region Static Variables

    public static readonly IsFormatWithTextPlaceholderSet Bad = new("bad", "Hello %@");
    public static IReadOnlyList<IsFormatWithTextPlaceholderSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(IsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private IsFormatWithTextPlaceholderSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class ConflictingFlagsSet {
    #region Static Variables

    public static readonly ConflictingFlagsSet Bad = new("bad", "Item %lld");
    public static IReadOnlyList<ConflictingFlagsSet> All { get; } = [Bad];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(IsFormat = true, AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private ConflictingFlagsSet(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

#endregion

#region Rejected text union fixtures

public sealed class CountOnlyLabel {
    #region Static Variables

    public static readonly CountOnlyLabel OnlyCount = new("onlyCount", "%lld tabs");
    public static IReadOnlyList<CountOnlyLabel> All { get; } = [OnlyCount];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized(IsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private CountOnlyLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

public sealed class PlainOnlyLabel {
    #region Static Variables

    public static readonly PlainOnlyLabel OnlyPlain = new("onlyPlain", "Plain");
    public static IReadOnlyList<PlainOnlyLabel> All { get; } = [OnlyPlain];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private PlainOnlyLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion
}

[ContractUnion(ResolvesToText = true)]
public abstract record PlainOnCountOnlyTitle;

public sealed record BadPlainCase(CountOnlyLabel Label) : PlainOnCountOnlyTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record CountOnPlainOnlyTitle;

public sealed record BadCountCase(PlainOnlyLabel Label, int Count) : CountOnPlainOnlyTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record NamedOnPlainOnlyTitle;

public sealed record BadNamedCase(PlainOnlyLabel Label, string Argument) : NamedOnPlainOnlyTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record UnsupportedShapeTitle;

public sealed record BadShapeCase(int First, int Second) : UnsupportedShapeTitle;

[ContractUnion(ResolvesToText = true, HasVisitor = true)]
public abstract record TextAndVisitorTitle;

public sealed record TextAndVisitorCase(string Text) : TextAndVisitorTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record MissingDateStyleTitle;

public sealed record MissingDateStyleCase(DateTimeOffset Date) : MissingDateStyleTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record MissingByteSizeStyleTitle;

public sealed record MissingByteSizeStyleCase(long Bytes) : MissingByteSizeStyleTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record MissingDurationStyleTitle;

public sealed record MissingDurationStyleCase(TimeSpan Duration) : MissingDurationStyleTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record MissingNumberStyleTitle;

public sealed record MissingNumberStyleCase(double Value) : MissingNumberStyleTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record MissingJoinStyleTitle;

public sealed record MissingJoinStyleCase(IReadOnlyList<MissingJoinStyleTitle> Parts) : MissingJoinStyleTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record SourceOnStyleTitle;

[LocalizedSource(nameof(DateTextStyle.Name))]
public sealed record SourceOnDateCase(DateTimeOffset Date, DateTextStyle Style) : SourceOnStyleTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record CrossUnionTitle;

public sealed record CrossUnionCase(SettingsLabel Label, SettingsHeading Other) : CrossUnionTitle;

[ContractUnion(ResolvesToText = true)]
public abstract record TwoTextOnSingleSlotTitle;

public sealed record BadTwoTextCase(SettingsLabel Label, string First, string Second) : TwoTextOnSingleSlotTitle;

public sealed record SentTextIntent(SettingsHeading Heading) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => throw new NotSupportedException();

    #endregion
}

#endregion

#region Query refresh fixtures

public sealed record SampleRefreshChangeA() : Change;

public sealed record SampleRefreshChangeB() : Change;

[RefreshedBy(typeof(SampleRefreshChangeB), typeof(SampleRefreshChangeA))]
public sealed record SampleDeclaredQuery() : Query<int> {
    #region Actions - Answering

    internal override int Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

public sealed record SampleUndeclaredQuery() : Query<int> {
    #region Actions - Answering

    internal override int Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

public sealed record SampleStandaloneQuery() : StandaloneQuery<int> {
    #region Actions - Answering

    internal override int Answer(StandaloneContext context) => throw new NotSupportedException();

    #endregion
}

[RefreshedBy(typeof(SampleRefreshChangeA))]
public sealed record RefreshedByStandaloneQuery() : StandaloneQuery<int> {
    #region Actions - Answering

    internal override int Answer(StandaloneContext context) => throw new NotSupportedException();

    #endregion
}

[RefreshedBy(typeof(SampleRefreshChangeA))]
public sealed record RefreshedByIntent() : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => throw new NotSupportedException();

    #endregion
}

[RefreshedBy(typeof(string))]
public sealed record RefreshedByNonChangeQuery() : Query<int> {
    #region Actions - Answering

    internal override int Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

[RefreshedBy(typeof(Change))]
public sealed record RefreshedByAbstractChangeQuery() : Query<int> {
    #region Actions - Answering

    internal override int Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

[RefreshedBy(typeof(SampleRefreshChangeA), typeof(SampleRefreshChangeA))]
public sealed record RefreshedByDuplicateQuery() : Query<int> {
    #region Actions - Answering

    internal override int Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

[RefreshedBy]
public sealed record RefreshedByEmptyQuery() : Query<int> {
    #region Actions - Answering

    internal override int Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

#endregion

#region Sent union fixtures

[ContractUnion]
public abstract record DirectResolvedUnion;

public sealed record DirectResolvedCase(FolderState DirectFolder) : DirectResolvedUnion;

public sealed record SendDirectResolvedUnion(DirectResolvedUnion Payload) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => throw new NotSupportedException();

    #endregion
}

[ContractUnion]
public abstract record NestedResolvedUnion;

public sealed record NestedResolvedCase(IReadOnlyList<PaletteProviderChip> Entries) : NestedResolvedUnion;

public sealed record QueryNestedResolvedUnion(NestedResolvedUnion Payload) : Query<int> {
    #region Actions - Answering

    internal override int Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

[ContractUnion]
public abstract record SelfResolvedUnion;

public sealed record SelfResolvedCase(int Count) : SelfResolvedUnion {
    #region Variables

    [Resolved]
    public bool IsPositive => Count > 0;

    #endregion
}

public sealed record SendSelfResolvedUnion(SelfResolvedUnion Payload) : Intent {
    #region Actions - Routing

    internal override IReadOnlyList<Change> Route(OhmApp app) => throw new NotSupportedException();

    #endregion
}

[ContractUnion]
public abstract record ReceivedResolvedUnion;

public sealed record ReceivedResolvedCase(FolderState DirectFolder) : ReceivedResolvedUnion;

public sealed record QueryReceivedResolvedUnion() : Query<ReceivedResolvedUnion> {
    #region Actions - Answering

    internal override ReceivedResolvedUnion Answer(OhmApp app) => throw new NotSupportedException();

    #endregion
}

#endregion

#region Sensitive field fixtures

[ContractUnion]
public abstract record SensitiveFixtureCase;

public sealed record MissingSensitiveDescription([property: Sensitive] string Secret) : SensitiveFixtureCase;

public sealed record SensitiveFixtureAnswer(
    [property: Sensitive] string Secret,
    IReadOnlyList<SensitiveFixtureValue>? Values) : SensitiveFixtureCase {
    #region Actions - Description

    public override string ToString() => "<redacted>";

    #endregion
}

public sealed record SensitiveFixtureEnvelope(SensitiveFixtureCase? Answer) : Change;

#endregion

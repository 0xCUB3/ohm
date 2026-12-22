using OhmKernel.Contracts;
using OhmKernel.Generator;
using OhmKernel.Native;
using OhmKernel.Tests.GeneratorFixtures;

using Xunit;

namespace OhmKernel.Tests;

/// Generator contract tests covering localized argument substitution, format
/// validation, performer/visitor emission, general text-resolving unions, and
/// unknown-tag failure paths.
public sealed class ContractGeneratorTests {
    #region Actions - Localized Substitution and Formats

    [Fact]
    public void TypeScriptSubstitutesLocalizedArgumentOnFixedSetMembers() {
        var schema = ContractSchema.Load(typeof(Intent).Assembly);
        string ts = TypeScriptEmitter.Emit(schema);

        Assert.Contains("const ShortcutCommand_SelectTab1: ShortcutCommand = Object.freeze(", ts, StringComparison.Ordinal);
        string selectTab1Line = ts.Split('\n').Single(line => line.StartsWith("const ShortcutCommand_SelectTab1:", StringComparison.Ordinal));
        Assert.Contains("title: \"Select Tab 1\"", selectTab1Line, StringComparison.Ordinal);
        Assert.DoesNotContain("%lld", selectTab1Line, StringComparison.Ordinal);

        string selectSpace9Line = ts.Split('\n').Single(line => line.StartsWith("const ShortcutCommand_SelectSpace9:", StringComparison.Ordinal));
        Assert.Contains("title: \"Select Space 9\"", selectSpace9Line, StringComparison.Ordinal);

        // IsFormat members keep their placeholder intact.
        string arcSourceLine = ts.Split('\n').Single(line => line.StartsWith("const ImportSource_Arc:", StringComparison.Ordinal));
        Assert.Contains("numberedSpaceName: \"Imported Arc Space %lld\"", arcSourceLine, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(typeof(TripleTextSet))]
    [InlineData(typeof(ThreeSlotMixedSet))]
    [InlineData(typeof(PositionalPlaceholderSet))]
    [InlineData(typeof(UnknownPlaceholderSet))]
    [InlineData(typeof(PlainWithCountPlaceholderSet))]
    [InlineData(typeof(IsFormatMissingPlaceholderSet))]
    [InlineData(typeof(IsFormatWithTextPlaceholderSet))]
    [InlineData(typeof(ConflictingFlagsSet))]
    public void LocalizedFormatValidationRejectsInvalidPlaceholderShapes(Type invalidSet) {
        Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([invalidSet]));
    }

    [Fact]
    public void PlaceholderGrammarAcceptsTwoSlotAndMixedFormats() {
        var schema = ContractSchema.Load([typeof(RichLabel)]);
        var set = Assert.Single(schema.Sets, candidate => candidate.Type == typeof(RichLabel));
        int textIndex = set.Properties.ToList().FindIndex(property => property.Name == nameof(RichLabel.Text));
        var formats = set.Members.ToDictionary(
            member => member.Name,
            member => ((LocalizedText)member.Values[textIndex]!).Format);

        Assert.Equal(LocalizedFormat.Plain, formats[nameof(RichLabel.Today)]);
        Assert.Equal(LocalizedFormat.Count, formats[nameof(RichLabel.PinTabs)]);
        Assert.Equal(LocalizedFormat.Text, formats[nameof(RichLabel.Remaining)]);
        Assert.Equal(LocalizedFormat.TextPair, formats[nameof(RichLabel.BytesOfTotal)]);
        Assert.Equal(LocalizedFormat.CountPair, formats[nameof(RichLabel.MatchesOfTotal)]);
        Assert.Equal(LocalizedFormat.TextAndCount, formats[nameof(RichLabel.HistoryVisits)]);
        Assert.Equal(LocalizedFormat.CountAndText, formats[nameof(RichLabel.MoveCountTo)]);
    }

    [Fact]
    public void CountPairsReadBothCountsAndHonorTheCatalogPluralArgument() {
        var schema = ContractSchema.Load([typeof(RichText), typeof(RichCountPairText)]);
        var catalog = StringCatalog.Parse("""
            { "strings": { "%lld of %lld": { "localizations": { "en": {
              "stringUnit": { "value": "%1$lld of %2$#@total@" },
              "substitutions": { "total": { "argNum": 2, "formatSpecifier": "lld",
                "variations": { "plural": {
                  "one": { "stringUnit": { "value": "%arg match" } },
                  "other": { "stringUnit": { "value": "%arg matches" } }
                } }
              } }
            } } } } }
            """);

        string swift = SwiftEmitter.EmitCodec(schema);
        string ts = TypeScriptEmitter.Emit(schema, catalog);
        Assert.Contains("return try value.localizedText(first: first, second: second)", swift, StringComparison.Ordinal);
        Assert.Contains("""String(localized: "\(first) of \(second)")""", swift, StringComparison.Ordinal);
        Assert.Contains("""one: "%1$lld of %2$lld match", other: "%1$lld of %2$lld matches" }), argument: 2""",
            ts, StringComparison.Ordinal);
        Assert.Contains("return formatRichLabelTextWithCounts(value, first, second);", ts, StringComparison.Ordinal);
        Assert.Contains("entry.argument === 1 ? first : second", ts, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(typeof(PlainOnCountOnlyTitle), typeof(BadPlainCase))]
    [InlineData(typeof(CountOnPlainOnlyTitle), typeof(BadCountCase))]
    [InlineData(typeof(NamedOnPlainOnlyTitle), typeof(BadNamedCase))]
    [InlineData(typeof(UnsupportedShapeTitle), typeof(BadShapeCase))]
    [InlineData(typeof(TextAndVisitorTitle), typeof(TextAndVisitorCase))]
    [InlineData(typeof(MissingDateStyleTitle), typeof(MissingDateStyleCase))]
    [InlineData(typeof(MissingByteSizeStyleTitle), typeof(MissingByteSizeStyleCase))]
    [InlineData(typeof(MissingDurationStyleTitle), typeof(MissingDurationStyleCase))]
    [InlineData(typeof(MissingNumberStyleTitle), typeof(MissingNumberStyleCase))]
    [InlineData(typeof(MissingJoinStyleTitle), typeof(MissingJoinStyleCase))]
    [InlineData(typeof(SourceOnStyleTitle), typeof(SourceOnDateCase))]
    [InlineData(typeof(CrossUnionTitle), typeof(CrossUnionCase))]
    [InlineData(typeof(TwoTextOnSingleSlotTitle), typeof(BadTwoTextCase))]
    public void TextUnionSchemaValidationRejectsMismatchedCaseShapes(Type root, Type member) {
        var types = root == typeof(CrossUnionTitle)
            ? new[] { root, member, typeof(SettingsHeading), typeof(SettingsLiteralHeading) }
            : new[] { root, member };
        Assert.Throws<ContractSchemaException>(() => ContractSchema.Load(types));
    }

    [Fact]
    public void ShapeRecognitionRejectsUnmatchedAndAmbiguousCases() {
        var unmatched = Assert.Throws<ContractSchemaException>(() =>
            ContractSchema.Load([typeof(UnsupportedShapeTitle), typeof(BadShapeCase)]));
        Assert.Contains("UnsupportedShapeTitle.BadShapeCase", unmatched.Message, StringComparison.Ordinal);
        foreach (var shape in ContractSchema.TextShapes) {
            Assert.Contains(shape.Name, unmatched.Message, StringComparison.Ordinal);
        }

        // Overlapping shape rules must fail with the case name and every conflicting shape.
        var schema = ContractSchema.Load([typeof(SettingsHeading), typeof(SettingsLiteralHeading)]);
        var root = schema.Roots.Single(candidate => candidate.Type == typeof(SettingsHeading));
        var member = Assert.Single(schema.Members(root));
        var overlapping = new List<TextCaseShape> {
            new("first-literal", "(string)", (fields, _) => fields.Count == 1, (_, _, _, _, _) => new LiteralTextCase(member)),
            new("second-literal", "(string)", (fields, _) => fields.Count == 1, (_, _, _, _, _) => new LiteralTextCase(member))
        };
        var ambiguous = Assert.Throws<ContractSchemaException>(() =>
            ContractSchema.SelectTextShape(overlapping, root, member, "SettingsHeading.SettingsLiteralHeading"));
        Assert.Contains("SettingsHeading.SettingsLiteralHeading", ambiguous.Message, StringComparison.Ordinal);
        Assert.Contains("first-literal", ambiguous.Message, StringComparison.Ordinal);
        Assert.Contains("second-literal", ambiguous.Message, StringComparison.Ordinal);

        // Every case of the full eleven-shape fixture matches exactly one production shape.
        var fullSchema = LoadRichTextSchema();
        var richRoot = fullSchema.Roots.Single(candidate => candidate.Type == typeof(RichText));
        foreach (var richMember in fullSchema.Members(richRoot)) {
            int matchCount = ContractSchema.TextShapes.Count(shape => shape.Matches(richMember.Record.Fields, richRoot));
            Assert.Equal(1, matchCount);
        }
    }

    [Fact]
    public void PlatformSentMessageCannotHoldATextResolvingUnion() {
        Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([
            typeof(SettingsHeading),
            typeof(SettingsPlainHeading),
            typeof(SentTextIntent)
        ]));
    }

    [Fact]
    public void PageRequestAnswerCannotHoldATextResolvingUnion() {
        var error = Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([
            typeof(RichText),
            typeof(RichLiteralText),
            typeof(BadPageTextRequest)
        ]));
        Assert.Contains("PageRequest answer", error.Message, StringComparison.Ordinal);
    }

    #endregion

    #region Actions - Sensitive fields

    [Fact]
    public void SensitiveRecordsRequireAnExplicitDescription() {
        var error = Assert.Throws<ContractSchemaException>(() =>
            ContractSchema.Load([typeof(SensitiveFixtureCase), typeof(MissingSensitiveDescription)]));
        Assert.Contains(nameof(MissingSensitiveDescription), error.Message, StringComparison.Ordinal);
        Assert.Contains("override ToString and redact", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void SensitivePropertiesAreConcealedOnRecordsAndNestedUnionCases() {
        var schema = ContractSchema.Load([
            typeof(SensitiveFixtureCase), typeof(SensitiveFixtureAnswer), typeof(SensitiveFixtureEnvelope)
        ]);

        string swift = SwiftEmitter.EmitContracts(schema);
        string ts = TypeScriptEmitter.Emit(schema);
        foreach (string name in new[] {
            nameof(SensitiveFixtureValue), nameof(SensitiveFixtureAnswer) }) {
            Assert.Contains($"extension {name}: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable", swift,
                StringComparison.Ordinal);
        }
        Assert.Contains("\"secret\": \"<redacted>\"", swift, StringComparison.Ordinal);
        Assert.Contains("hideSensitiveProperty(value, \"secret\", fields.secret);", ts, StringComparison.Ordinal);
        Assert.Contains("fields.values.map(item => protectSensitiveFixtureValue({ ...item }, item))", ts, StringComparison.Ordinal);
        Assert.Contains("fields.answer.$kind === \"SensitiveFixtureAnswer\"", ts, StringComparison.Ordinal);
    }

    #endregion

    #region Actions - Performers and Visitors

    [Fact]
    public void PerformerAndVisitorEmitExhaustiveDispatchInSwiftAndTypeScript() {
        var schema = ContractSchema.Load([
            typeof(SampleAction),
            typeof(RunAlpha),
            typeof(RunBeta),
            typeof(SettingsHeading),
            typeof(SettingsPlainHeading),
            typeof(SettingsCountHeading),
            typeof(SettingsNamedHeading),
            typeof(SettingsLiteralHeading),
            typeof(SettingsAlternateHeading),
            typeof(SettingsNode),
            typeof(SettingsEntry),
            typeof(SettingsDivider)
        ]);

        string swift = SwiftEmitter.EmitContracts(schema);
        string ts = TypeScriptEmitter.Emit(schema);

        // Swift performer: @MainActor protocol + exhaustive switch with no default.
        Assert.Contains("@MainActor\nprotocol SampleActionPerformer {\n", swift, StringComparison.Ordinal);
        Assert.Contains("    func runAlpha(_ value: RunAlpha)\n", swift, StringComparison.Ordinal);
        Assert.Contains("    func runBeta(_ value: RunBeta)\n", swift, StringComparison.Ordinal);
        string performMethod = Slice(swift, "@MainActor func perform(on performer: any SampleActionPerformer)", "\n}\n");
        Assert.Contains("case .runAlpha(let value): performer.runAlpha(value)", performMethod, StringComparison.Ordinal);
        Assert.Contains("case .runBeta(let value): performer.runBeta(value)", performMethod, StringComparison.Ordinal);
        Assert.DoesNotContain("default:", performMethod, StringComparison.Ordinal);

        // Swift visitor: generic @MainActor protocol + exhaustive switch with no default.
        Assert.Contains("@MainActor\nprotocol SettingsNodeVisitor<Result> {\n    associatedtype Result\n", swift, StringComparison.Ordinal);
        Assert.Contains("    func settingsDivider(_ value: SettingsDivider) -> Result\n", swift, StringComparison.Ordinal);
        Assert.Contains("    func settingsEntry(_ value: SettingsEntry) -> Result\n", swift, StringComparison.Ordinal);
        string visitMethod = Slice(swift, "@MainActor func visit<V: SettingsNodeVisitor>(with visitor: V) -> V.Result", "\n}\n");
        Assert.Contains("case .settingsDivider(let value): visitor.settingsDivider(value)", visitMethod, StringComparison.Ordinal);
        Assert.Contains("case .settingsEntry(let value): visitor.settingsEntry(value)", visitMethod, StringComparison.Ordinal);
        Assert.DoesNotContain("default:", visitMethod, StringComparison.Ordinal);

        // TypeScript performer: interface + frozen typed table + throwing forwarder.
        Assert.Contains("export interface SampleActionPerformer {\n", ts, StringComparison.Ordinal);
        Assert.Contains("    runAlpha(value: RunAlpha): void;\n", ts, StringComparison.Ordinal);
        Assert.Contains("    runBeta(value: RunBeta): void;\n", ts, StringComparison.Ordinal);
        Assert.Contains("[K in SampleAction[\"$kind\"]]: (performer: SampleActionPerformer, value: Extract<SampleAction, { $kind: K }>) => void;", ts, StringComparison.Ordinal);
        Assert.Contains("export function performSampleAction(value: SampleAction, performer: SampleActionPerformer): void", ts, StringComparison.Ordinal);
        Assert.Contains("throw new Error(`Unknown SampleAction kind:", ts, StringComparison.Ordinal);

        // TypeScript visitor: generic interface + frozen typed table + throwing forwarder.
        Assert.Contains("export interface SettingsNodeVisitor<T> {\n", ts, StringComparison.Ordinal);
        Assert.Contains("    settingsDivider(value: SettingsDivider): T;\n", ts, StringComparison.Ordinal);
        Assert.Contains("    settingsEntry(value: SettingsEntry): T;\n", ts, StringComparison.Ordinal);
        Assert.Contains("[K in SettingsNode[\"$kind\"]]: <T>(visitor: SettingsNodeVisitor<T>, value: Extract<SettingsNode, { $kind: K }>) => T;", ts, StringComparison.Ordinal);
        Assert.Contains("export function visitSettingsNode<T>(value: SettingsNode, visitor: SettingsNodeVisitor<T>): T", ts, StringComparison.Ordinal);
        Assert.Contains("throw new Error(`Unknown SettingsNode kind:", ts, StringComparison.Ordinal);
    }

    [Fact]
    public void SwiftGetsOnlyWhatItsSourcesUseAndEverythingAUnionTheyReadCanHold() {
        var schema = ContractSchema.Load([
            typeof(SampleAction), typeof(RunAlpha), typeof(RunBeta), typeof(SampleFixedSlot), typeof(SampleStandaloneQuery)
        ]);

        // A comment uses nothing, and a union Swift reads brings every member.
        var use = SwiftUse.Of(schema, [("App/Reader.swift", "let action = try SampleAction(from: &reader) // SampleFixedSlot")]);
        string contracts = SwiftEmitter.EmitContracts(schema, use);
        string codec = SwiftEmitter.EmitCodec(schema, use);
        Assert.Contains("struct RunAlpha:", contracts, StringComparison.Ordinal);
        Assert.Contains("self = .runBeta(try RunBeta(from: &reader))", codec, StringComparison.Ordinal);
        Assert.Contains("default: throw WireError.malformed(\"Unknown SampleAction tag \\(tag)\")", codec, StringComparison.Ordinal);
        Assert.DoesNotContain("SampleActionPerformer", contracts, StringComparison.Ordinal);
        Assert.DoesNotContain("SampleStandaloneQuery", codec, StringComparison.Ordinal);
        foreach (string unused in (string[])[nameof(SampleFixedSlot), nameof(SampleStandaloneQuery)])
            Assert.Contains($"@available(*, unavailable, message: \"Run Scripts/control-plane/generate-contracts.sh.\") enum {unused} {{}}",
                contracts, StringComparison.Ordinal);
    }

    [Fact]
    public void SwiftReadsEveryIntentAnAnswerItUsesCanHold() {
        var schema = ContractSchema.Load(typeof(Intent).Assembly);

        // The answer holds an intent Swift sends back without naming it.
        var use = SwiftUse.Of(schema, [("App/Settings.swift", "core.ask(WebsiteDataRemoval(")]);
        string codec = SwiftEmitter.EmitCodec(schema, use);

        foreach (var member in schema.Members(ContractRoot.Intent))
            Assert.Contains($"case {member.Tag}: return try {member.Name}(from: &reader)", codec, StringComparison.Ordinal);
        Assert.DoesNotContain("static func decodeQuery", codec, StringComparison.Ordinal);
    }

    [Fact]
    public void ResponderEmitsOptionalCaseMethodsInTypeScript() {
        var schema = ContractSchema.Load([typeof(SampleAction), typeof(RunAlpha), typeof(RunBeta)]);

        string ts = TypeScriptEmitter.Emit(schema);
        string methods = Slice(ts, "export interface SampleActionResponder<TContext = void, TResult = void>", "\n}\n");
        Assert.Contains("runAlpha?(value: RunAlpha, context: TContext): TResult | undefined;", methods, StringComparison.Ordinal);
        Assert.Contains("runBeta?(value: RunBeta, context: TContext): TResult | undefined;", methods, StringComparison.Ordinal);

        string responder = Slice(ts, "export abstract class SampleActionResponder<TContext = void, TResult = void>", "\n}\n");
        Assert.Contains("public respond(value: SampleAction, context: TContext): TResult | undefined", responder, StringComparison.Ordinal);
        Assert.Contains("case \"RunAlpha\": return this.runAlpha?.(value, context);", responder, StringComparison.Ordinal);
        Assert.Contains("case \"RunBeta\": return this.runBeta?.(value, context);", responder, StringComparison.Ordinal);
        Assert.DoesNotContain("runAlpha(", responder, StringComparison.Ordinal);
        Assert.DoesNotContain("runBeta(", responder, StringComparison.Ordinal);
        Assert.DoesNotContain("SampleActionResponder", SwiftEmitter.EmitContracts(schema), StringComparison.Ordinal);
    }

    [Fact]
    public void ClosedFixedSetPerformerAndVisitorEmitExhaustiveDispatchAndRejectOpenSets() {
        var schema = ContractSchema.Load([typeof(SampleFixedSlot)]);
        string swift = SwiftEmitter.EmitContracts(schema);
        string ts = TypeScriptEmitter.Emit(schema);

        // Swift performer: @MainActor protocol + exhaustive switch over every member tag.
        Assert.Contains("@MainActor\nprotocol SampleFixedSlotPerformer {\n    func firstSlot()\n    func secondSlot()\n}", swift, StringComparison.Ordinal);
        string swiftPerform = Slice(swift, "@MainActor func perform(on performer: any SampleFixedSlotPerformer)", "\n}\n");
        Assert.Contains("case Self.firstSlot.tag: performer.firstSlot()", swiftPerform, StringComparison.Ordinal);
        Assert.Contains("case Self.secondSlot.tag: performer.secondSlot()", swiftPerform, StringComparison.Ordinal);
        Assert.Contains("default: preconditionFailure(\"Unknown SampleFixedSlot tag \\(tag)\")", swiftPerform, StringComparison.Ordinal);

        // Swift visitor: generic @MainActor protocol + exhaustive switch over every member tag.
        Assert.Contains("@MainActor\nprotocol SampleFixedSlotVisitor<Result> {\n    associatedtype Result\n    func firstSlot() -> Result\n    func secondSlot() -> Result\n}", swift, StringComparison.Ordinal);
        string swiftVisit = Slice(swift, "@MainActor func visit<V: SampleFixedSlotVisitor>(with visitor: V) -> V.Result", "\n}\n");
        Assert.Contains("case Self.firstSlot.tag: visitor.firstSlot()", swiftVisit, StringComparison.Ordinal);
        Assert.Contains("case Self.secondSlot.tag: visitor.secondSlot()", swiftVisit, StringComparison.Ordinal);
        Assert.Contains("default: preconditionFailure(\"Unknown SampleFixedSlot tag \\(tag)\")", swiftVisit, StringComparison.Ordinal);

        // TypeScript performer and visitor: interfaces + frozen tables + throwing forwarders.
        Assert.Contains("export interface SampleFixedSlotPerformer {\n    firstSlot(): void;\n    secondSlot(): void;\n}", ts, StringComparison.Ordinal);
        Assert.Contains("const sampleFixedSlotPerformers: readonly ((performer: SampleFixedSlotPerformer) => void)[] = Object.freeze([", ts, StringComparison.Ordinal);
        Assert.Contains("export function performSampleFixedSlot(value: SampleFixedSlot, performer: SampleFixedSlotPerformer): void", ts, StringComparison.Ordinal);
        Assert.Contains("throw new Error(`Unknown SampleFixedSlot tag: ${value.tag}.`);", ts, StringComparison.Ordinal);

        Assert.Contains("export interface SampleFixedSlotVisitor<T> {\n    firstSlot(): T;\n    secondSlot(): T;\n}", ts, StringComparison.Ordinal);
        Assert.Contains("const sampleFixedSlotVisitors: readonly (<T>(visitor: SampleFixedSlotVisitor<T>) => T)[] = Object.freeze([", ts, StringComparison.Ordinal);
        Assert.Contains("export function visitSampleFixedSlot<T>(value: SampleFixedSlot, visitor: SampleFixedSlotVisitor<T>): T", ts, StringComparison.Ordinal);

        // Open sets cannot declare [HasVisitor] or [HasPerformer].
        Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([typeof(OpenVisitorSet)]));
        Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([typeof(OpenPerformerSet)]));
    }

    #endregion

    #region Actions - Text Resolution

    [Fact]
    public void TextResolutionWorksGenericallyForAnUnrelatedUnionInSwiftAndTypeScript() {
        var schema = ContractSchema.Load([
            typeof(SettingsHeading),
            typeof(SettingsAlternateHeading),
            typeof(SettingsCountHeading),
            typeof(SettingsLiteralHeading),
            typeof(SettingsNamedHeading),
            typeof(SettingsPlainHeading),
            typeof(SettingsNode),
            typeof(SettingsEntry),
            typeof(SettingsDivider)
        ]);

        string swiftContracts = SwiftEmitter.EmitContracts(schema);
        string swiftCodec = SwiftEmitter.EmitCodec(schema);
        string ts = TypeScriptEmitter.Emit(schema);

        // Swift contracts: fields typed as String; no union enum or case structs emitted.
        Assert.Contains("struct SettingsEntry: Equatable, Sendable {\n    let heading: String\n}", swiftContracts, StringComparison.Ordinal);
        Assert.DoesNotContain("enum SettingsHeading", swiftContracts, StringComparison.Ordinal);
        Assert.DoesNotContain("struct SettingsPlainHeading", swiftContracts, StringComparison.Ordinal);

        // Swift codec: CoreCodec decoder + String(localized:) literals with comments + throwing defaults.
        string swiftDecoder = Slice(swiftCodec, "static func decodeSettingsHeading(from reader: inout WireReader)", "\n    }\n");
        Assert.Contains("return String(localized: value.shortHeading ?? value.fullHeading)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try value.localizedHeading(count: count)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try reader.readString()", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try value.localizedHeading(argument: argument)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try SettingsLabel(from: &reader).localizedPlainHeading()", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("throw WireError.malformed(\"Unknown SettingsHeading tag \\(tag)\")", swiftDecoder, StringComparison.Ordinal);

        Assert.Contains("String(localized: \"General\", comment: \"Heading for general settings.\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("String(localized: \"\\(count) items\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("String(localized: \"Settings for \\(argument)\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("throw WireError.malformed(\"SettingsLabel \\(name) has no plain heading\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("throw WireError.malformed(\"SettingsLabel \\(name) does not take a count\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("throw WireError.malformed(\"SettingsLabel \\(name) does not take a text argument\")", swiftCodec, StringComparison.Ordinal);

        // Receive-only records and unions omit Swift encode(into:).
        string settingsEntryCodec = Slice(swiftCodec, "extension SettingsEntry {", "\n}\n");
        Assert.DoesNotContain("func encode(into", settingsEntryCodec, StringComparison.Ordinal);

        // TypeScript: fields typed as string; readSettingsHeading throws on mismatch or unknown tag.
        Assert.Contains("export interface SettingsEntry {\n    readonly $kind: \"SettingsEntry\";\n    readonly heading: string;\n}", ts, StringComparison.Ordinal);
        Assert.DoesNotContain("export type SettingsHeading", ts, StringComparison.Ordinal);
        Assert.DoesNotContain("export interface SettingsPlainHeading", ts, StringComparison.Ordinal);
        Assert.DoesNotContain("export function writeSettingsEntry", ts, StringComparison.Ordinal);
        Assert.DoesNotContain("export function writeSettingsNode", ts, StringComparison.Ordinal);

        string tsDecoder = Slice(ts, "export function readSettingsHeading(reader: WireReader): string", "\n}\n");
        Assert.Contains("return value.shortHeading ?? value.fullHeading;", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("throw new Error(`SettingsLabel ${value.name} does not take a count.`);", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("return textFormat.plural(forms, count, [count]);", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("throw new Error(`SettingsLabel ${value.name} does not take a text argument.`);", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("return textFormat.format(template, [argument]);", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("throw new Error(`SettingsLabel ${value.name} has no plain heading.`);", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("throw new Error(`Unknown SettingsHeading tag ${tag}.`);", tsDecoder, StringComparison.Ordinal);
    }

    [Fact]
    public void RichTextUnionEmitsAllElevenCasesWithDepthGuardNullableChecksAndPlurals() {
        var schema = LoadRichTextSchema();
        var catalog = StringCatalog.Parse("""
            {
              "sourceLanguage": "en",
              "strings": {
                "Pin %lld Tabs": {
                  "localizations": {
                    "en": {
                      "variations": {
                        "plural": {
                          "one": { "stringUnit": { "state": "translated", "value": "Pin Tab" } },
                          "other": { "stringUnit": { "state": "translated", "value": "Pin %lld Tabs" } }
                        }
                      }
                    }
                  }
                },
                "%lld days ago": {
                  "localizations": {
                    "en": {
                      "variations": {
                        "plural": {
                          "one": { "stringUnit": { "state": "translated", "value": "%lld day ago" } },
                          "other": { "stringUnit": { "state": "translated", "value": "%lld days ago" } }
                        }
                      }
                    }
                  }
                },
                "%@ · %lld visits": {
                  "localizations": {
                    "en": {
                      "variations": {
                        "plural": {
                          "one": { "stringUnit": { "state": "translated", "value": "%1$@ · %2$lld visit" } },
                          "other": { "stringUnit": { "state": "translated", "value": "%1$@ · %2$lld visits" } }
                        }
                      }
                    }
                  }
                }
              }
            }
            """);

        string swiftCodec = SwiftEmitter.EmitCodec(schema);
        string ts = TypeScriptEmitter.Emit(schema, catalog);

        // Swift decoder has depth guard and all eleven shapes.
        string swiftDecoder = Slice(swiftCodec, "static func decodeRichText(from reader: inout WireReader, depth: Int = 0)", "\n    }\n");
        Assert.Contains("guard depth <= 8 else {", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("try decodeRichText(from: &reader, depth: depth + 1)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return bytes.formatted(.byteCount(style: style.isBinary ? .binary : .file))", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return style.format(date)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return style.format(duration)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return style.format(value)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try style.join(parts)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try value.localizedText(first: first, second: second)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try value.localizedText(argument: argument, count: count)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try value.localizedText(count: count, argument: argument)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try RichLabel(from: &reader).localizedPlainOptionalText()", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try value.localizedOptionalText(count: count)", swiftDecoder, StringComparison.Ordinal);
        Assert.Contains("return try value.localizedOptionalText(argument: argument)", swiftDecoder, StringComparison.Ordinal);

        // Swift accessors keep String(localized:) literals with comments and throwing defaults.
        Assert.Contains("String(localized: \"Today\", comment: \"Heading for today.\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("String(localized: \"\\(first) of \\(second)\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("String(localized: \"\\(argument) · \\(count) visits\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("String(localized: \"Move \\(count) to \\(argument)\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("String(localized: \"\\(first), \\(second)\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("String(localized: \"\\(first) · \\(second)\")", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("extension DateTextStyle {", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("extension DurationTextStyle {", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("extension NumberTextStyle {", swiftCodec, StringComparison.Ordinal);
        Assert.Contains("extension TextJoinStyle {", swiftCodec, StringComparison.Ordinal);

        // TypeScript decoder has depth guard, plural tables, nullable checks, and receive-only writeQueryAnswer throw.
        Assert.Contains("import { type PluralForms, TextFormat } from \"./TextFormat\";", ts, StringComparison.Ordinal);
        Assert.Contains("1: Object.freeze({ one: \"Pin Tab\", other: \"Pin %lld Tabs\" }),", ts, StringComparison.Ordinal);
        Assert.Contains("2: Object.freeze({ other: \"%lld widgets\" }),", ts, StringComparison.Ordinal);
        Assert.Contains("5: Object.freeze({ one: \"%1$@ · %2$lld visit\", other: \"%1$@ · %2$lld visits\" }),", ts, StringComparison.Ordinal);
        Assert.Contains("1: Object.freeze({ one: \"%lld day ago\", other: \"%lld days ago\" }),", ts, StringComparison.Ordinal);

        string tsDecoder = Slice(ts, "export function readRichText(reader: WireReader, depth = 0): string", "\n}\n");
        Assert.Contains("if (depth > 8)", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("readRichText(reader, depth + 1)", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.date(date, style)", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.byteSize(bytes, style)", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.duration(duration, style)", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.number(value, style)", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.join(style, parts)", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.format(template, [first, second])", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.plural(forms, count, [argument, count])", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("textFormat.plural(forms, count, [count, argument])", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("if (text === null || text.includes(\"%lld\") || text.includes(\"%@\"))", tsDecoder, StringComparison.Ordinal);
        Assert.Contains("if (template === null || template.split(\"%@\").length - 1 !== 1 || template.includes(\"%lld\"))", tsDecoder, StringComparison.Ordinal);

        string tsWriteQueryAnswer = Slice(ts, "export function writeQueryAnswer", "\n}\n");
        Assert.Contains("throw new Error(\"ReadRichTextReport answer is receive-only and cannot be written.\");", tsWriteQueryAnswer, StringComparison.Ordinal);
        Assert.Contains("throw new Error(\"ReadMenuReport answer is receive-only and cannot be written.\");", tsWriteQueryAnswer, StringComparison.Ordinal);
    }

    [Fact]
    public void StringCatalogParsesDirectAndSubstitutionPluralsWithoutChangingFingerprints() {
        var originalCatalog = StringCatalog.Parse("""
            {
              "sourceLanguage": "en",
              "strings": {
                "Pin %lld Tabs": {
                  "localizations": {
                    "en": {
                      "variations": {
                        "plural": {
                          "one": { "stringUnit": { "state": "translated", "value": "Pin Tab" } },
                          "other": { "stringUnit": { "state": "translated", "value": "Pin %lld Tabs" } }
                        }
                      }
                    }
                  }
                },
                "Delete “%@” and its %lld Sub-Spaces?": {
                  "localizations": {
                    "en": {
                      "stringUnit": { "state": "translated", "value": "Delete “%1$@” and its %2$#@subSpaces@?" },
                      "substitutions": {
                        "subSpaces": {
                          "argNum": 2,
                          "formatSpecifier": "lld",
                          "variations": {
                            "plural": {
                              "one": { "stringUnit": { "state": "translated", "value": "Sub-Space" } },
                              "other": { "stringUnit": { "state": "translated", "value": "%arg Sub-Spaces" } }
                            }
                          }
                        }
                      }
                    }
                  }
                },
                "Duplicate %lld Tabs": {}
              }
            }
            """);
        var mutatedCatalog = StringCatalog.Parse("""
            {
              "sourceLanguage": "en",
              "strings": {
                "Pin %lld Tabs": {
                  "localizations": {
                    "en": {
                      "variations": {
                        "plural": {
                          "one": { "stringUnit": { "state": "translated", "value": "Pin Single Tab" } },
                          "other": { "stringUnit": { "state": "translated", "value": "Pin %lld Tabs" } }
                        }
                      }
                    }
                  }
                }
              }
            }
            """);

        var subPlurals = originalCatalog.EnglishPlurals("Delete “%@” and its %lld Sub-Spaces?");
        Assert.NotNull(subPlurals);
        Assert.Equal("Delete “%1$@” and its Sub-Space?", subPlurals["one"]);
        Assert.Equal("Delete “%1$@” and its %2$lld Sub-Spaces?", subPlurals["other"]);
        Assert.Null(originalCatalog.EnglishPlurals("Duplicate %lld Tabs"));

        // Schema canonical form and engine canonical form are independent of the catalog,
        // while TypeScript output reflects catalog edits so `--check` fails on drift.
        var schema = ContractSchema.Load(typeof(Intent).Assembly);
        string tsOriginal = TypeScriptEmitter.Emit(schema, originalCatalog);
        string tsMutated = TypeScriptEmitter.Emit(schema, mutatedCatalog);
        Assert.NotEqual(tsOriginal, tsMutated);
        Assert.Contains("one: \"Pin Tab\"", tsOriginal, StringComparison.Ordinal);
        Assert.Contains("one: \"Pin Single Tab\"", tsMutated, StringComparison.Ordinal);
    }

    #endregion

    #region Actions - Unknown Tags and Wire Round-Trips

    [Fact]
    public void UnknownUnionTagThrowsInCoreCodecAndEmittedDecoders() {
        var unknownTag = AppClient.Encode(writer => writer.WriteTag(999));

        Assert.Throws<WireFormatException>(() => ContractCodec.ReadPlatformAction(new WireReader(unknownTag)));
        Assert.Throws<WireFormatException>(() => ContractCodec.ReadMenuRow(new WireReader(unknownTag)));
        Assert.Throws<WireFormatException>(() => ContractCodec.ReadMenuIcon(new WireReader(unknownTag)));
        Assert.Throws<WireFormatException>(() => ContractCodec.ReadMenuTitle(new WireReader(unknownTag)));
        Assert.Throws<WireFormatException>(() => ContractCodec.ReadMenuChoice(new WireReader(unknownTag)));

        // Round-trip representative base records through the generated C# codec.
        var inspector = new ShowWebInspectorPanel(Guid.NewGuid(), InspectorPanel.Network);
        var inspectorBytes = AppClient.Encode(writer => ContractCodec.WritePlatformAction(writer, inspector));
        var inspectorReader = new WireReader(inspectorBytes);
        Assert.Equal(inspector, ContractCodec.ReadPlatformAction(inspectorReader));
        inspectorReader.EnsureEnd();

        var noteRow = new MenuNoteRow(MenuLabel.TabsSelected.WithCount(3), new SymbolMenuIcon("checkmark.circle.fill"));
        var rowBytes = AppClient.Encode(writer => ContractCodec.WriteMenuRow(writer, noteRow));
        var rowReader = new WireReader(rowBytes);
        Assert.Equal(noteRow, ContractCodec.ReadMenuRow(rowReader));
        rowReader.EnsureEnd();

        // Generated Swift and TypeScript decoders throw on unknown tags.
        var schema = ContractSchema.Load(typeof(Intent).Assembly);
        string swiftCodec = SwiftEmitter.EmitCodec(schema);
        string ts = TypeScriptEmitter.Emit(schema);
        foreach (string root in new[] { "PlatformAction", "MenuRow", "MenuIcon", "MenuTitle", "MenuChoice" }) {
            Assert.Contains($"throw WireError.malformed(\"Unknown {root} tag \\(tag)\")", swiftCodec, StringComparison.Ordinal);
            Assert.Contains($"throw new Error(`Unknown {root} tag ${{tag}}.`);", ts, StringComparison.Ordinal);
        }
    }

    #endregion

    #region Actions - Query Refresh

    [Theory]
    [InlineData(typeof(RefreshedByIntent), "concrete Query")]
    [InlineData(typeof(RefreshedByNonChangeQuery), "concrete Change")]
    [InlineData(typeof(RefreshedByAbstractChangeQuery), "concrete Change")]
    [InlineData(typeof(RefreshedByDuplicateQuery), "more than once")]
    [InlineData(typeof(RefreshedByEmptyQuery), "at least one Change")]
    [InlineData(typeof(RefreshedByStandaloneQuery), "standalone query")]
    public void RefreshedByValidationRejectsMisuses(Type invalidType, string expectedFragment) {
        var error = Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([
            invalidType,
            typeof(SampleRefreshChangeA),
            typeof(SampleRefreshChangeB)
        ]));
        Assert.Contains(invalidType.Name, error.Message, StringComparison.Ordinal);
        Assert.Contains(expectedFragment, error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void TypeScriptEmitsFrozenQueryRefreshedByTableForDeclaredUndeclaredAndStandaloneQueries() {
        var schema = ContractSchema.Load([
            typeof(SampleRefreshChangeA),
            typeof(SampleRefreshChangeB),
            typeof(SampleDeclaredQuery),
            typeof(SampleUndeclaredQuery),
            typeof(SampleStandaloneQuery)
        ]);

        string ts = TypeScriptEmitter.Emit(schema);
        string swift = SwiftEmitter.EmitContracts(schema);

        string table = Slice(ts, "const queryRefreshedBy:", "});\n");
        Assert.Contains("Object.freeze({", table, StringComparison.Ordinal);
        Assert.Contains("SampleDeclaredQuery: Object.freeze({ SampleRefreshChangeA: true, SampleRefreshChangeB: true }),",
            table, StringComparison.Ordinal);
        Assert.Contains("const noQueryRefreshChanges = Object.freeze({});", ts, StringComparison.Ordinal);
        Assert.Contains("SampleStandaloneQuery: noQueryRefreshChanges,", table, StringComparison.Ordinal);
        Assert.Contains("SampleUndeclaredQuery: null,", table, StringComparison.Ordinal);

        string lookup = Slice(ts, "export function isQueryRefreshedBy(query: Query, change: Change): boolean", "\n}\n");
        Assert.Contains("return changes === null || Object.hasOwn(changes, change.$kind);", lookup, StringComparison.Ordinal);

        Assert.DoesNotContain("refreshedBy", swift, StringComparison.OrdinalIgnoreCase);
    }

    #endregion

    #region Actions - Sent Unions

    [Fact]
    public void SentUnionHoldingResolvedRecordDirectlyIsRejected() {
        var error = Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([
            typeof(DirectResolvedUnion),
            typeof(DirectResolvedCase),
            typeof(SendDirectResolvedUnion)
        ]));
        Assert.Contains("DirectResolvedUnion", error.Message, StringComparison.Ordinal);
        Assert.Contains("DirectResolvedCase", error.Message, StringComparison.Ordinal);
        Assert.Contains("DirectFolder", error.Message, StringComparison.Ordinal);
        Assert.Contains("FolderState", error.Message, StringComparison.Ordinal);
        Assert.Contains("seeds do not pass through unions yet", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void SentUnionHoldingResolvedRecordThroughRecordsAndListsIsRejected() {
        var error = Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([
            typeof(NestedResolvedUnion),
            typeof(NestedResolvedCase),
            typeof(QueryNestedResolvedUnion)
        ]));
        Assert.Contains("NestedResolvedUnion", error.Message, StringComparison.Ordinal);
        Assert.Contains("NestedResolvedCase", error.Message, StringComparison.Ordinal);
        Assert.Contains("Entries", error.Message, StringComparison.Ordinal);
        Assert.Contains("SearchProvider", error.Message, StringComparison.Ordinal);
        Assert.Contains("seeds do not pass through unions yet", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void SentUnionCaseWithResolvedPropertyIsRejected() {
        var error = Assert.Throws<ContractSchemaException>(() => ContractSchema.Load([
            typeof(SelfResolvedUnion),
            typeof(SelfResolvedCase),
            typeof(SendSelfResolvedUnion)
        ]));
        Assert.Contains("SelfResolvedUnion", error.Message, StringComparison.Ordinal);
        Assert.Contains("SelfResolvedCase", error.Message, StringComparison.Ordinal);
        Assert.Contains("seeds do not pass through unions yet", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void ReceivedUnionHoldingResolvedRecordIsAllowed() {
        var schema = ContractSchema.Load([
            typeof(ReceivedResolvedUnion),
            typeof(ReceivedResolvedCase),
            typeof(QueryReceivedResolvedUnion)
        ]);
        Assert.Contains(schema.Roots, root => root.Name == nameof(ReceivedResolvedUnion));
    }

    #endregion

    #region Actions - Extraction

    private static ContractSchema LoadRichTextSchema() => ContractSchema.Load([
        typeof(RichText),
        typeof(RichLiteralText),
        typeof(RichPlainText),
        typeof(RichNullablePlainText),
        typeof(RichCountText),
        typeof(RichNullableCountText),
        typeof(RichOneText),
        typeof(RichNullableOneText),
        typeof(RichTwoText),
        typeof(RichTextAndCountText),
        typeof(RichCountAndTextText),
        typeof(RichDateText),
        typeof(RichByteSizeText),
        typeof(RichDurationText),
        typeof(RichNumberText),
        typeof(RichJoinedText),
        typeof(ReadRichTextReport),
        typeof(ReadMenuReport),
        typeof(MenuTitle),
        typeof(MenuLiteralTitle),
        typeof(MenuRow),
        typeof(MenuSectionHeaderRow)
    ]);

    private static string Slice(string source, string startMarker, string endMarker) {
        int start = source.IndexOf(startMarker, StringComparison.Ordinal);
        Assert.True(start >= 0, $"Missing marker: {startMarker}");
        int end = source.IndexOf(endMarker, start, StringComparison.Ordinal);
        Assert.True(end >= 0, $"Missing end marker after {startMarker}: {endMarker}");
        return source[start..(end + endMarker.Length)];
    }

    #endregion
}

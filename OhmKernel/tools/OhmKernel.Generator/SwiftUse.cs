using System.Text.RegularExpressions;

namespace OhmKernel.Generator;

/// What the Apple apps use of the contract, which is all the Swift emitter
/// writes. It starts from the contract types the hand-written Swift sources
/// name and follows them through their fields, their answers and the unions
/// they hold, each in the directions its values cross the wire: a union Swift
/// reads brings every member, so a message the core may send is never left
/// out. A type only another platform uses is written as an unavailable name
/// that says to generate again.
internal sealed class SwiftUse {
    #region Types

    /// Swift holds the type, reads it from the wire, or writes it there.
    private enum Reach { Held, Read, Written }

    #endregion

    #region Variables

    private readonly ContractSchema schema;
    /// Every word of the hand-written sources, or null to emit everything.
    private readonly HashSet<string>? words;
    private readonly Dictionary<Reach, HashSet<object>> reached =
        Enum.GetValues<Reach>().ToDictionary(reach => reach, _ => new HashSet<object>());
    private readonly Dictionary<Type, ContractRecord> records;
    private readonly Dictionary<Type, ContractSet> sets;
    private readonly Dictionary<Type, (ContractRoot Root, ContractMember Member)> sent = [];

    #endregion

    #region Constructors

    private SwiftUse(ContractSchema schema, HashSet<string>? words) {
        this.schema = schema;
        this.words = words;
        records = schema.Records.ToDictionary(record => record.Type);
        sets = schema.Sets.ToDictionary(set => set.Type);
        foreach (var root in schema.Roots.Where(root => root.PlatformSends))
            foreach (var member in schema.Members(root)) sent[member.Record.Type] = (root, member);
    }

    /// The whole contract, whatever uses it.
    public static SwiftUse Everything(ContractSchema schema) => new(schema, null);

    /// What `sources`, the hand-written Swift, use. A line's `//` comment is
    /// not code, so it names nothing.
    public static SwiftUse Of(ContractSchema schema, IEnumerable<(string Path, string Text)> sources) {
        ArgumentNullException.ThrowIfNull(schema);
        ArgumentNullException.ThrowIfNull(sources);
        var words = new HashSet<string>(StringComparer.Ordinal);
        var readers = new HashSet<string>(StringComparer.Ordinal);
        var reader = new Regex(@"\b(?<name>\w+)(?:\.Seed)?\(from: &", RegexOptions.CultureInvariant);
        foreach (var (_, text) in sources) {
            string code = string.Join('\n', text.Split('\n').Select(line => line.Split("//", 2)[0]));
            foreach (Match word in Regex.Matches(code, @"\w+", RegexOptions.CultureInvariant)) words.Add(word.Value);
            foreach (Match call in reader.Matches(code)) readers.Add(call.Groups["name"].Value);
        }
        var use = new SwiftUse(schema, words);
        use.Start(readers);
        return use;
    }

    #endregion

    #region Actions - Reach

    private void Start(HashSet<string> readers) {
        // Every query says which changes refresh it, and the core publishes them all.
        if (schema.Roots.Contains(ContractRoot.Change)) Mark(ContractRoot.Change, Reach.Read);
        foreach (var root in schema.Roots.Where(root => !root.PlatformSends && !root.ResolvesToText && Names(root.Name)))
            Mark(root, Reach.Read);
        var embedded = new HashSet<object>(schema.Roots.SelectMany(schema.Members).Select(member => member.Record.Type));
        foreach (var field in schema.Records.SelectMany(record => record.Wire)
            .Concat(schema.Sets.SelectMany(set => set.Properties)).Select(field => field.Type)
            .Concat(sent.Values.Select(message => message.Member.Answer).OfType<FieldType>())) {
            var type = field;
            while (type is ListField or OptionalField) type = type is ListField list ? list.Element : ((OptionalField)type).Value;
            if (type is RecordField record) embedded.Add(record.Type);
        }
        foreach (var record in schema.Records.Where(record => Names(record.Name) || Names($"{record.Name}Model"))) {
            // A configuration crosses once, on its own, so nothing else says that Swift writes it.
            Mark(record.Type, embedded.Contains(record.Type) ? Reach.Held : Reach.Written);
        }
        foreach (var type in schema.Sets.Select(set => (set.Type, set.Name)).Concat(schema.Enums.Select(item => (item.Type, item.Name))))
            if (Names(type.Name)) Mark(type.Type, Reach.Held);
        foreach (var type in schema.Records.Select(record => (record.Type, record.Name))
            .Concat(schema.Sets.Select(set => (set.Type, set.Name))).Concat(schema.Enums.Select(item => (item.Type, item.Name))))
            if (readers.Contains(type.Name)) Mark(type.Type, Reach.Read);
    }

    private void Mark(object key, Reach reach) {
        if (!reached[reach].Add(key)) return;
        if (reach != Reach.Held) Mark(key, Reach.Held);
        switch (key) {
            case ContractRoot root:
                foreach (var member in schema.Members(root)) Mark(member.Record.Type, reach);
                break;
            case RootField union:
                foreach (var member in schema.Members(union)) Mark(member.Record.Type, reach);
                break;
            case Type type when records.TryGetValue(type, out var record):
                foreach (var field in record.Wire) Follow(field.Type, reach);
                foreach (var constant in record.Statics) Follow(constant.Type, Reach.Held);
                if (reach == Reach.Held && sent.TryGetValue(type, out var message)) {
                    Mark(type, Reach.Written);
                    if (message.Member.Answer is { } answer) Follow(answer, Reach.Read);
                }
                break;
            // A set crosses as its tag; Swift spells its members' data.
            case Type type when sets.TryGetValue(type, out var set):
                foreach (var property in set.Properties) Follow(property.Type, Reach.Held);
                foreach (var constant in set.Constants) Follow(constant.Type, Reach.Held);
                break;
        }
    }

    private void Follow(FieldType type, Reach reach) {
        switch (type) {
            case RecordField record: Mark(record.Type, reach); break;
            case SetField set: Mark(set.Type, reach); break;
            case EnumField item: Mark(item.Type, reach); break;
            case ListField list: Follow(list.Element, reach); break;
            case OptionalField optional: Follow(optional.Value, reach); break;
            // Swift holds a message it sends as `any Intent` and a text as a
            // String; only reading one off the wire needs what it could be.
            case RootField { Root: { PlatformSends: true } or { ResolvesToText: true } } union:
                if (reach == Reach.Read) Mark(union.Base is null ? union.Root : union, reach);
                break;
            case RootField union: Mark(union.Root, reach); break;
        }
    }

    #endregion

    #region Actions - Answers

    /// Whether the sources name `word`, such as a union's visitor.
    public bool Names(string word) => words?.Contains(word) ?? true;

    /// Whether Swift gets the type or received union `key` at all.
    public bool Emits(object key) => words is null || reached[Reach.Held].Contains(key);

    /// Whether Swift reads `key`, a type or a union, off the wire.
    public bool Reads(object key) => words is null || reached[Reach.Read].Contains(key);

    /// Whether Swift writes `key`, a type or a union, onto the wire.
    public bool Writes(object key) => words is null || reached[Reach.Written].Contains(key);

    #endregion
}

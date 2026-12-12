namespace OhmKernel.Contracts;

/// Marks a record that holds a password or a file of them, or a one-time
/// code or the key that makes it. The core keeps no such record: none is
/// reachable from a change, the session it stores or the sync journal, and its
/// text form names no secret. A containment test checks both.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class HoldsSecretsAttribute : Attribute;

/// Marks a record property whose value the generated platform diagnostics
/// conceal. Its codec still reads and writes the value. The C# record must
/// provide its own redacting ToString override.
[AttributeUsage(AttributeTargets.Property, Inherited = false)]
public sealed class SensitiveAttribute : Attribute;

/// Marks a fixed set's string member as user-facing English text. The
/// generator gives Swift a `LocalizedStringResource` built from the literal, so
/// Xcode extracts it into the string catalog. A string member named after it
/// with `Comment` appended, such as `TitleComment` for `Title`, is the note for
/// translators and reaches Swift only as the resource's comment.
[AttributeUsage(AttributeTargets.Property)]
public sealed class LocalizedAttribute : Attribute {
    #region Variables

    /// An int member of the same set whose value the text carries. Where the
    /// member has a value, the text spells it `%lld` exactly once, and Swift
    /// interpolates the value there, so every member shares the one catalog
    /// key: `Select Tab %lld` reaches Swift as "Select Tab \(3)".
    public string? Argument { get; set; }

    /// The text is a format that spells `%lld` exactly once for a number the
    /// core supplies when it writes the text into data, such as a Space's
    /// ordinal. Swift receives the format whole, localizes it and hands it back
    /// to the core, so the catalog key keeps its `%lld`.
    public bool IsFormat { get; set; }

    /// Each non-null member's text may be plain English, `%lld`, `%@`,
    /// `%@` + `%@`, `%@` + `%lld`, `%lld` + `%@`, or `%lld` + `%lld`.
    /// More than two placeholders, positional specifiers and unknown `%`
    /// tokens are rejected.
    public bool AllowsFormat { get; set; }

    #endregion
}

/// Marks an abstract contract record as a union root whose concrete records
/// cross the wire by their tag in ordinal name order. A root may ask the
/// generator for an exhaustive performer, an exhaustive value-returning
/// visitor, a partial TypeScript responder, or direct decoding into localized text.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class ContractUnionAttribute : Attribute {
    #region Variables

    /// Emits a performer protocol/interface with one method per case and an
    /// exhaustive forwarder on the union, so a new case fails to compile on
    /// every platform until handled.
    public bool HasPerformer { get; set; }

    /// Emits a generic visitor protocol/interface with one method per case and
    /// an exhaustive forwarder returning the visitor's result.
    public bool HasVisitor { get; set; }

    /// Emits a TypeScript responder whose case methods do nothing by default.
    public bool HasResponder { get; set; }

    /// Decodes every field of this union directly into localized text in Swift
    /// (`String`) and English text in TypeScript (`string`), from each case's
    /// `[Localized]` source and arguments.
    public bool ResolvesToText { get; set; }

    #endregion
}

/// Names the `[Localized]` property of a fixed set that a case of a
/// `[ContractUnion(ResolvesToText = true)]` union reads when the set declares
/// more than one `[Localized]` property.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class LocalizedSourceAttribute : Attribute {
    #region Variables

    /// The primary `[Localized]` property on the case's fixed set.
    public string Property { get; }

    /// The non-null `[Localized]` property used when `Property` is null on a
    /// member.
    public string? Fallback { get; set; }

    #endregion

    #region Constructors

    public LocalizedSourceAttribute(string property) {
        ArgumentException.ThrowIfNullOrWhiteSpace(property);
        Property = property;
    }

    #endregion
}

/// Marks a record whose constructor normalizes its fields, so two spellings of
/// one value are equal: `SiteOrigin` lowercases its scheme and host and fills a
/// web scheme's default port. Every stored value is already normalized, so
/// equality and hashing over the fields are correct, and Swift receives the
/// struct as `Hashable`.
///
/// Swift's struct has no memberwise initializer. The codec makes it through a
/// labeled wire initializer, `init(normalized …)`, from values the core wrote
/// after normalizing them, and nothing else may call it; the generator refuses
/// a Swift source that does. The platform writes the initializer with the
/// natural labels, which normalizes the same way the constructor does.
///
/// It changes nothing on the wire: the schema fingerprint does not name it.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class NormalizedOnConstructionAttribute : Attribute;

/// Marks a record the Apple read model keeps as an object views observe field
/// by field. Swift receives `<Record>Model`, a main-actor observable class with
/// one property per field, built from a value and updated from the next one by
/// assigning only the fields that differ, so a tab's new title notifies the
/// readers of that title and no one else. A record with an `Id` keeps it as the
/// model's fixed identity.
///
/// It changes nothing on the wire: the schema fingerprint does not name it.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class ObservedAttribute : Attribute;

/// Marks a fixed set that also has members made at runtime, such as a
/// Space's custom search engines beside the built-in ones. Its static
/// instances are still the members `All` lists and `Named` finds; a runtime
/// member is made by the set's own factory and is told apart by its `Name`.
///
/// A runtime member has no index in `All`, so an open set never crosses the
/// wire. Swift receives a struct with a memberwise initializer, so a platform
/// can describe a runtime member it keeps, and two values are equal when their
/// names are.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class OpenSetAttribute : Attribute;

/// Marks a closed fixed set so the generator emits an exhaustive performer
/// protocol/interface with one method per member and a forwarding method or
/// function, so a new member fails to compile on every platform until handled.
/// Rejected on an `[OpenSet]`, whose runtime members have no fixed tag.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class HasPerformerAttribute : Attribute;

/// Marks a closed fixed set so the generator emits a generic exhaustive
/// visitor protocol/interface with one method per member and a forwarding
/// method or function returning the visitor's result. Rejected on an
/// `[OpenSet]`, whose runtime members have no fixed tag.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class HasVisitorAttribute : Attribute;

/// Marks a record's computed property as a value the core resolves from the
/// record's fields and publishes with it, so no platform works out the rule
/// again: a tab arrives with its icon mode already decided.
///
/// It crosses the wire from the core after the record's fields, and Swift
/// receives it as a field of its own. It never travels to the core: where a
/// message a platform sends holds the record, the platform builds the
/// record's generated seed, its fields alone, and the core resolves the rest
/// when it reads it. No stored or synced format holds it, since the
/// hand-written codecs write only the fields.
[AttributeUsage(AttributeTargets.Property, Inherited = false)]
public sealed class ResolvedAttribute : Attribute;

/// Declares the concrete `Change` types that can alter a query's answer when
/// the query's own arguments stay the same. A query without this attribute is
/// refreshed by every change.
///
/// It changes nothing on the wire: the schema fingerprint does not name it.
[AttributeUsage(AttributeTargets.Class, Inherited = false)]
public sealed class RefreshedByAttribute : Attribute {
    #region Variables

    /// The concrete `Change` types that can alter the query's answer.
    public IReadOnlyList<Type> Changes { get; }

    #endregion

    #region Constructors

    public RefreshedByAttribute(params Type[] changes) {
        ArgumentNullException.ThrowIfNull(changes);
        Changes = [.. changes];
    }

    #endregion
}

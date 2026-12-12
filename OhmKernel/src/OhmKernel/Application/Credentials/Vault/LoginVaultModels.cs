using System.Buffers;
using System.Text;
using System.Text.Json.Serialization;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

/// The outcome of a native vault operation. Results carry no credential values.
public enum LoginVaultStatus { Success, Unavailable, Cancelled, BadRecord, StaleRevision, NoOffer }

internal enum LoginVaultRecordKind { KeyCheck = 0, WebLogin = 1, Address = 2, Card = 3 }

internal sealed record LoginVaultRevision(Guid Id, Guid Owner, long Revision);

internal sealed record LoginVaultEntry(LoginVaultRevision Version, LoginVaultDescriptor? Descriptor);

internal sealed record LoginVaultInventory(LoginVaultStatus Status, IReadOnlyList<LoginVaultEntry> Entries);

internal sealed record LoginVaultWrite(LoginVaultStatus Status, LoginVaultRevision? Version = null);

internal sealed record LoginVaultHeader(Guid Id, int Wrapping, byte[] WrappedKey, byte[] KeyCheck);

internal sealed record LoginVaultRow(LoginVaultRevision Version, LoginVaultRecordKind Kind, int Schema, byte[] Envelope);

/// Consumes an opened secret synchronously, while the vault owns the buffer.
internal delegate LoginVaultStatus OpenLogin(LoginVaultDescriptor descriptor, ReadOnlySpan<byte> password);

internal delegate void VisitLogin(LoginVaultRevision revision, LoginVaultDescriptor? descriptor, ReadOnlySpan<byte> password);

internal delegate LoginVaultDescriptor EditLogin(LoginVaultDescriptor descriptor, ReadOnlySpan<byte> password);

internal sealed record HttpAuthenticationScope(AuthenticationScheme Method, string Realm);

#endregion

/// The logical descriptor for a local login. Its encrypted payload
/// pairs it with the UTF-8 password, as the Keychain item does on Apple platforms.
[HoldsSecrets]
internal sealed record LoginVaultDescriptor(CredentialOrigin Origin, string Username, string? DisplayName,
    double CreatedAt, double UpdatedAt, double? LastUsedAt, double? PasswordChangedAt,
    IReadOnlyList<CredentialOrigin>? AdditionalSites = null, string? Notes = null, string? OneTimeCodeLink = null,
    HttpAuthenticationScope? HttpAuthentication = null) {
    #region Static Variables

    internal const int MaximumSites = 24;
    internal const int MaximumNotesLength = 10_000;
    internal const int MaximumCodeLinkLength = 8_192;
    internal const int MaximumRealmLength = 1_024;

    #endregion
    #region Variables

    internal bool IsValid => Origin is { IsValid: true } && Username is { Length: <= CredentialRecord.MaximumUsernameLength }
        && DisplayName is null or { Length: <= CredentialRecord.MaximumUsernameLength }
        && double.IsFinite(CreatedAt) && double.IsFinite(UpdatedAt)
        && (LastUsedAt is not { } used || double.IsFinite(used))
        && (PasswordChangedAt is not { } changed || double.IsFinite(changed))
        && IsUtf16(Username) && (DisplayName is null || IsUtf16(DisplayName))
        && (Notes is null || Notes.Length <= MaximumNotesLength && IsUtf16(Notes))
        && (OneTimeCodeLink is null || OneTimeCodeLink.Length <= MaximumCodeLinkLength && IsUtf16(OneTimeCodeLink))
        && Sites.Count <= MaximumSites && Sites.All(site => site is { IsValid: true } && site != Origin)
        && Sites.Distinct().Count() == Sites.Count
        && (HttpAuthentication is not { } auth || Origin.Scheme == WebScheme.Https.Name && Enum.IsDefined(auth.Method)
            && auth.Realm is { Length: <= MaximumRealmLength } && IsUtf16(auth.Realm)
            && Sites.Count == 0 && OneTimeCodeLink is null);

    [JsonIgnore]
    internal bool SupportsOneTimeCodes => HttpAuthentication is null;
    internal IReadOnlyList<CredentialOrigin> Sites => AdditionalSites ?? [];

    #endregion

    #region Actions - Reading

    internal bool Fills(CredentialOrigin page) => HttpAuthentication is null && (Origin.Fills(page) || Sites.Any(site => site.Fills(page)));

    internal bool MatchesProtectionSpace(CredentialOrigin origin, HttpAuthenticationScope scope) =>
        Origin == origin && HttpAuthentication == scope;

    internal CredentialRecord Account(Guid id) => new(id, Username, UpdatedAt, LastUsedAt);

    private static bool IsUtf16(ReadOnlySpan<char> text) {
        while (!text.IsEmpty) {
            if (Rune.DecodeFromUtf16(text, out _, out int consumed) != OperationStatus.Done) return false;
            text = text[consumed..];
        }
        return true;
    }

    public override string ToString() => nameof(LoginVaultDescriptor);

    #endregion
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, IgnoreReadOnlyProperties = true)]
[JsonSerializable(typeof(LoginVaultDescriptor))]
internal sealed partial class LoginVaultJson : JsonSerializerContext;

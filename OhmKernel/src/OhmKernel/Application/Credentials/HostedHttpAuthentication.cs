using System.Security.Cryptography;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

internal sealed record HttpAuthenticationChallenge(Guid Page, CredentialOrigin Origin, HttpAuthenticationScope ProtectionSpace);

internal delegate LoginVaultStatus DeliverHttpAuthentication(string username, ReadOnlySpan<byte> password);

#endregion

/// A native attempt may save only after the engine confirms its own retry.
internal sealed class HostedHttpAuthentication(OhmApp app, LoginVault vault, Guid window) : IDisposable {
    #region Variables

    private HttpAuthenticationChallenge? challenge;
    private LoginPageScope? assignment;
    private (LoginVaultDescriptor Descriptor, byte[] Password, LoginVaultRevision? Revision)? pending;
    private bool disposed;

    #endregion

    #region Actions - Challenges

    internal string? Begin(HttpAuthenticationChallenge request, bool retry, DeliverHttpAuthentication deliver) {
        lock (app.Gate) {
            Clear();
            if (disposed) return null;
            challenge = request;
            assignment = Scope(request, CredentialUse.Fill);
            var saving = Scope(request, CredentialUse.OfferSave);
            var decision = new HttpAuthenticationChallengePlan(assignment is not null, request.Origin.IsSecure,
                retry ? 1 : 0, assignment is not null, AttemptedSameProtectionSpace: retry).Answer(new(app.Clock.Now));
            if (decision.UsesStoredCredential && assignment is { } live) {
                var entry = Find(live, request);
                if (entry is not null) _ = vault.Read(entry.Version, (descriptor, password) =>
                    descriptor.MatchesProtectionSpace(request.Origin, request.ProtectionSpace)
                        ? deliver(descriptor.Username, password) : LoginVaultStatus.StaleRevision);
            }
            return decision.AllowsSaving ? saving?.SpaceLabel : null;
        }
    }

    internal void Submit(Guid page, string username, ReadOnlySpan<byte> password, bool save) {
        lock (app.Gate) {
            if (!save || challenge is not { } request || request.Page != page || assignment is not { } expected
                || Scope(request, CredentialUse.OfferSave) is not { } live || !expected.SameAssignment(live))
                return;
            var existing = Find(live, request, username);
            var decision = new HttpAuthenticationSavePlan(true, request.Origin.IsSecure, save, existing is not null)
                .Answer(new(app.Clock.Now));
            if (!decision.ShouldSave || !LoginVaultCipher.ValidPassword(password)) return;
            var now = app.Clock.Now.ToUnixTimeMilliseconds() / 1000d;
            var descriptor = existing?.Descriptor is { } previous
                ? previous with { UpdatedAt = now, PasswordChangedAt = now, LastUsedAt = now }
                : new LoginVaultDescriptor(request.Origin, username,
                    request.ProtectionSpace.Realm.Length == 0
                        ? "HTTP authentication" : $"HTTP authentication ({request.ProtectionSpace.Realm})",
                    now, now, now, now, HttpAuthentication: request.ProtectionSpace);
            if (!descriptor.IsValid) return;
            ClearPassword();
            pending = (descriptor, password.ToArray(), existing?.Version);
        }
    }

    internal void Finish(Guid page, bool succeeded) {
        lock (app.Gate) {
            if (challenge is not { } request || request.Page != page) return;
            try {
                if (!succeeded || pending is not { } submitted || assignment is not { } expected
                    || Scope(request, CredentialUse.OfferSave) is not { } live || !expected.SameAssignment(live)) return;
                if (submitted.Revision is { } revision) {
                    _ = vault.Update(revision, submitted.Descriptor, submitted.Password);
                    return;
                }
                _ = vault.Create(live.Owners[0], submitted.Descriptor, submitted.Password, live.Owners, default);
            } finally {
                Clear();
            }
        }
    }

    private LoginPageScope? Scope(HttpAuthenticationChallenge request, CredentialUse use) =>
        request.Origin.Scheme == WebScheme.Https.Name && Enum.IsDefined(request.ProtectionSpace.Method)
        && request.ProtectionSpace.Realm.Length <= LoginVaultDescriptor.MaximumRealmLength
            ? LoginPageScope.ForHttpAuthentication(app, window, request.Page, request.Origin, use) : null;

    private LoginVaultEntry? Find(LoginPageScope scope, HttpAuthenticationChallenge request, string? username = null) {
        var rows = vault.Inventory(scope.Owners);
        return rows.Entries.Where(entry => entry.Descriptor is { } saved
                && saved.MatchesProtectionSpace(request.Origin, request.ProtectionSpace)
                && (username is null || string.Equals(username, saved.Username, StringComparison.Ordinal)))
            .MaxBy(entry => entry.Descriptor!.LastUsedAt ?? entry.Descriptor.UpdatedAt);
    }

    #endregion

    #region Mutators

    private void ClearPassword() {
        if (pending is { } candidate) CryptographicOperations.ZeroMemory(candidate.Password);
        pending = null;
    }

    private void Clear() {
        challenge = null;
        assignment = null;
        ClearPassword();
    }

    public void Dispose() {
        lock (app.Gate) {
            disposed = true;
            Clear();
        }
    }

    #endregion
}

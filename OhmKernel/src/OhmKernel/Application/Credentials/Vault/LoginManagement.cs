using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

internal sealed record ManagedLogin(Guid Id, Guid Owner, string Revision, string Website, string Username,
    string? Name, IReadOnlyList<string> Concerns, IReadOnlyList<string> AdditionalSites, bool HasNotes, bool HasCode);

[HoldsSecrets]
internal sealed record LoginEditorDetails(string Notes, string Websites, string? CodeChange = null) {
    #region Actions - Presentation

    public override string ToString() => nameof(LoginEditorDetails);

    #endregion
}

internal sealed record LoginManagementSpace(Guid Id, string Name, bool IsLocked);

internal sealed record LoginManagementFilter(string Search, string Sort, string Concern);

internal sealed record LoginManagementList(Guid? Space, IReadOnlyList<LoginManagementSpace> Spaces,
    IReadOnlyList<LoginManagementSpace> Group, IReadOnlyList<ManagedLogin> Records, int Unreadable, bool Available, int OwnedCount = 0);

#endregion

/// The native password manager reads the same Space groups and local records as
/// filling. Only labels, revisions and findings leave this class for display.
internal sealed partial class LoginManagement(OhmApp app, LoginVault vault, Guid windowId) {
    #region Actions - Listing

    internal LoginManagementList List(Guid requestedSpace, LoginManagementFilter filter) {
        lock (app.Gate) {
            var workspace = Workspace();
            if (workspace is null) return new(null, [], [], [], 0, false);
            IReadOnlyList<LoginManagementSpace> spaces = [.. workspace.Current.Spaces
                .Where(space => !workspace.IsDeleting(space.Id))
                .Select(space => new LoginManagementSpace(space.Id, space.Settings.Name, !CanOpen(workspace, space)))];
            Guid spaceId = requestedSpace == Guid.Empty ? app.Device.Opened(windowId).ShownSpaceId : requestedSpace;
            if (Scope(workspace, spaceId) is not { } owners) return new(spaceId, spaces, [], [], 0, false);
            var group = owners.Select(id => spaces.First(space => space.Id == id)).ToArray();

            var inventory = new List<HealthReading>();
            int unreadable = 0;
            byte[] key = RandomNumberGenerator.GetBytes(32);
            try {
                var status = vault.VisitLogins(owners, (revision, descriptor, password) => {
                    if (descriptor is null) {
                        unreadable++;
                        return;
                    }
                    var digest = Convert.ToHexString(HMACSHA256.HashData(key, password));
                    var characters = new char[Encoding.UTF8.GetCharCount(password)];
                    try {
                        Encoding.UTF8.GetChars(password, characters);
                        bool weak = CheckedCredential.IsWeakPassword(characters, descriptor.Origin, descriptor.Username);
                        inventory.Add(new(revision, descriptor, digest, weak));
                    } finally {
                        CryptographicOperations.ZeroMemory(MemoryMarshal.AsBytes(characters.AsSpan()));
                    }
                });
                if (status != LoginVaultStatus.Success) return new(spaceId, spaces, group, [], 0, false);
            } finally {
                CryptographicOperations.ZeroMemory(key);
            }
            var sharing = inventory.CountBy(item => item.Digest).ToDictionary();
            var sort = LoginManagementSort.Named(filter.Sort);
            string query = filter.Search.Trim();
            var records = inventory
                .Select(item => (Item: item, Concerns: item.Concerns(sharing[item.Digest] > 1)))
                .Where(row => row.Item.Matches(query) && (filter.Concern.Length == 0 || row.Concerns.Contains(filter.Concern)))
                .OrderBy(row => row.Item, Comparer<HealthReading>.Create((left, right) =>
                    sort.Compare(left.Descriptor, right.Descriptor)))
                .ThenBy(row => row.Item.Descriptor.Origin.Host, StringComparer.CurrentCultureIgnoreCase)
                .ThenBy(row => row.Item.Descriptor.Username, StringComparer.CurrentCultureIgnoreCase)
                .ThenBy(row => row.Item.Revision.Id)
                .Select(row => row.Item.Summary(row.Concerns)).ToArray();
            return new(spaceId, spaces, group, records, unreadable, true, inventory.Count(item => item.Revision.Owner == spaceId));
        }
    }

    #endregion

    #region Actions - Protected access

    internal LoginVaultStatus Read(Guid space, LoginVaultRevision revision, OpenLogin sink) {
        lock (app.Gate) {
            return Scope(Workspace(), space)?.Contains(revision.Owner) == true
                ? vault.Read(revision, sink) : LoginVaultStatus.StaleRevision;
        }
    }

    internal LoginVaultStatus Save(Guid space, LoginVaultRevision? revision, string website, string username,
        ReadOnlyMemory<byte> password, LoginEditorDetails? details = null) {
        if (Origin(website) is not { } origin) return LoginVaultStatus.BadRecord;
        var additionalSites = details is null ? null : Sites(origin, details.Websites);
        if (details is not null && (additionalSites is null || details.Notes.Length > LoginVaultDescriptor.MaximumNotesLength))
            return LoginVaultStatus.BadRecord;
        string? codeLink = null;
        if (details?.CodeChange is { Length: > 0 } text) {
            codeLink = ReadSetup(text).Setup?.Link().Link;
            if (codeLink is null) return LoginVaultStatus.BadRecord;
        }
        lock (app.Gate) {
            var workspace = Workspace();
            if (Scope(workspace, space) is not { } owners) return LoginVaultStatus.StaleRevision;
            if (revision is null && workspace?.Current.ViewedSpace(space)?.Settings.CredentialPreferences.IsEnabled != true)
                return LoginVaultStatus.NoOffer;
            double now = app.Clock.Now.ToUnixTimeMilliseconds() / 1000d;
            if (revision is null)
                return vault.Create(owners[0], new(origin, username.Trim(), null, now, now, null, now, additionalSites, details?.Notes, codeLink),
                    password, owners, default).Status;
            if (!owners.Contains(revision.Owner)) return LoginVaultStatus.StaleRevision;
            return vault.Edit(revision, owners, (descriptor, previous) => descriptor with {
                Origin = descriptor.HttpAuthentication is null ? origin : descriptor.Origin,
                Username = descriptor.HttpAuthentication is null ? username.Trim() : username,
                AdditionalSites = descriptor.HttpAuthentication is null
                    ? additionalSites ?? descriptor.Sites.Where(site => site != origin).ToArray() : null,
                Notes = details?.Notes ?? descriptor.Notes,
                OneTimeCodeLink = descriptor.SupportsOneTimeCodes
                    ? details?.CodeChange is null ? descriptor.OneTimeCodeLink : codeLink : null,
                UpdatedAt = now,
                PasswordChangedAt = previous.SequenceEqual(password.Span) ? descriptor.PasswordChangedAt ?? descriptor.UpdatedAt : now,
            }, password);
        }
    }

    /// Reads a setup preview or the selected account's current code only for a native recipient.
    internal LoginVaultStatus ReadCode(Guid space, LoginVaultRevision revision, string? preview,
        Func<OneTimeCodeReading?, string, int, LoginVaultStatus> sink) =>
        Read(space, revision, (descriptor, _) => {
            var text = preview ?? descriptor.OneTimeCodeLink;
            if (!descriptor.SupportsOneTimeCodes || text is null) return LoginVaultStatus.NoOffer;
            var parsed = ReadSetup(text);
            if (parsed.Setup is not { } setup)
                return sink(null, (parsed.Refusal ?? CodeSetupRefusal.NotASetup).Message, 0);
            string title = string.Join(" · ", new[] { setup.Issuer, setup.Account }.Where(name => name.Length > 0));
            double now = app.Clock.Now.ToUnixTimeMilliseconds() / 1000d;
            var reading = setup.ReadingAt(now);
            return sink(reading, title.Length == 0 ? "One-time code" : title, (int)Math.Ceiling(reading.ValidUntil - now));
        });

    private static ParsedCodeSetup ReadSetup(string text) {
        var parsed = OneTimeCodeSetup.Read(text);
        return parsed.Setup?.Link().Link.Length > OneTimeCodeSetup.MaximumTextLength
            ? new(null, CodeSetupRefusal.NotASetup) : parsed;
    }

    internal LoginVaultStatus Remove(Guid space, IReadOnlyList<LoginVaultRevision> revisions) {
        lock (app.Gate) {
            if (Scope(Workspace(), space) is not { } owners || revisions.Any(revision => !owners.Contains(revision.Owner)))
                return LoginVaultStatus.StaleRevision;
            return vault.Remove(revisions);
        }
    }

    internal LoginVaultStatus RemoveUnreadable(Guid space) {
        lock (app.Gate) {
            return Scope(Workspace(), space) is { } owners ? vault.RemoveUnreadable(owners) : LoginVaultStatus.StaleRevision;
        }
    }

    internal LoginVaultStatus Move(Guid space, IReadOnlyList<LoginVaultRevision> revisions, Guid destination) {
        lock (app.Gate) {
            var workspace = Workspace();
            if (space == destination || Scope(workspace, space) is not { } owners
                || revisions.Any(revision => !owners.Contains(revision.Owner)) || Scope(workspace, destination) is null)
                return LoginVaultStatus.StaleRevision;
            return vault.Move(revisions, destination);
        }
    }

    #endregion

    #region Actions - Scope

    internal bool ShowsSettings() {
        lock (app.Gate) {
            if (app.Device.OpenWindow(windowId) is not { } window
                || Workspace()?.Current.ViewedSpace(window.ShownSpaceId) is not { } shown
                || window.Tab(shown.Id) is not { } tab) return false;
            return shown.Tabs.Any(item => item.Id == tab && item.NativeView == NativeView.Settings);
        }
    }

    private NativeSessionAuthority? Workspace() {
        if (app.Device.OpenWindow(windowId) is not { } window) return null;
        var workspace = app.Workspace(window.WorkspaceId);
        return workspace.Kind.KeepsFile && !workspace.IsPrivateBrowsing ? workspace : null;
    }

    private static bool CanOpen(NativeSessionAuthority workspace, SpaceState space) {
        if (workspace.IsDeleting(space.Id) || workspace.IsLocked(space)) return false;
        if (!space.Settings.RequiresAuthentication) return true;
        if (workspace.Access is not { } access) return false;
        lock (access) return access.IsNativelyUnlocked(new(space.Id, space.OwnProfileId));
    }

    internal string? PendingUnlockName(Guid spaceId, Guid request) {
        lock (app.Gate) {
            var workspace = Workspace();
            if (workspace?.Current.ViewedSpace(spaceId) is not { } space || !space.Settings.RequiresAuthentication
                || workspace.IsDeleting(spaceId) || workspace.Access is not { } access) return null;
            lock (access) return access.AwaitsNativeVerification(new(spaceId, space.OwnProfileId), request) ? space.Settings.Name : null;
        }
    }

    internal bool AttestUnlock(Guid spaceId, Guid request) {
        lock (app.Gate) {
            var workspace = Workspace();
            if (workspace?.Current.ViewedSpace(spaceId) is not { } space || !space.Settings.RequiresAuthentication
                || workspace.IsDeleting(spaceId) || workspace.Access is not { } access) return false;
            lock (access) return access.AttestNativeVerification(new(spaceId, space.OwnProfileId), request);
        }
    }

    private IReadOnlyList<Guid>? Scope(NativeSessionAuthority? workspace, Guid space) {
        if (workspace?.Current.ViewedSpace(space) is not { } selected || !CanOpen(workspace, selected)) return null;
        var access = new CredentialAccess(workspace.WorkspaceId, space, CredentialUse.Read).Answer(app);
        return access.Refusal is null && access.Vaults.All(id => workspace.Current.ViewedSpace(id) is { } member && CanOpen(workspace, member))
            ? access.Vaults : null;
    }

    private static IReadOnlyList<CredentialOrigin>? Sites(CredentialOrigin primary, string websites) {
        var sites = new List<CredentialOrigin>();
        foreach (string website in websites.Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)) {
            if (Origin(website) is not { } site) return null;
            if (site != primary && !sites.Contains(site)) sites.Add(site);
            if (sites.Count > LoginVaultDescriptor.MaximumSites) return null;
        }
        return sites.AsReadOnly();
    }

    private static CredentialOrigin? Origin(string website) {
        string text = website.Trim();
        if (text.Length == 0 || text.Any(char.IsWhiteSpace)) return null;
        if (!text.Contains("://", StringComparison.Ordinal)) text = $"https://{text}";
        if (!Uri.TryCreate(text, UriKind.Absolute, out var address) || address.UserInfo.Length != 0
            || new WebAddress(text).Origin is not { } origin || CredentialOrigin.CanonicalHost(origin.Host) is not { } host)
            return null;
        return new CredentialOrigin(origin.Scheme, host, origin.Port) is { IsValid: true } canonical ? canonical : null;
    }

    #endregion

    #region Types

    private sealed record HealthReading(LoginVaultRevision Revision, LoginVaultDescriptor Descriptor, string Digest,
        bool IsWeak) {
        #region Actions - Reading

        internal IReadOnlyList<string> Concerns(bool reused) =>
            [.. PasswordConcern.Of(Descriptor.Origin, IsWeak, reused).Select(concern => concern.Name)];

        internal bool Matches(string query) => query.Length == 0
            || Descriptor.Username.Contains(query, StringComparison.CurrentCultureIgnoreCase)
            || Descriptor.Origin.Spelling.Contains(query, StringComparison.CurrentCultureIgnoreCase)
            || Descriptor.Sites.Any(site => site.Spelling.Contains(query, StringComparison.CurrentCultureIgnoreCase))
            || Descriptor.DisplayName?.Contains(query, StringComparison.CurrentCultureIgnoreCase) == true;

        internal ManagedLogin Summary(IReadOnlyList<string> concerns) => new(Revision.Id, Revision.Owner,
            Revision.Revision.ToString(System.Globalization.CultureInfo.InvariantCulture), Descriptor.Origin.Spelling,
            Descriptor.Username, Descriptor.DisplayName, concerns, Descriptor.Sites.Select(site => site.Spelling).ToArray(),
            !string.IsNullOrEmpty(Descriptor.Notes), Descriptor.OneTimeCodeLink is not null);

        #endregion
    }

    #endregion
}

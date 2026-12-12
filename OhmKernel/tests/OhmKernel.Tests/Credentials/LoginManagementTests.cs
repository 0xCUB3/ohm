using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Actions - Password management

    [Fact]
    public void ManagedLoginsKeepGroupOwnershipAndRejectStaleSelections() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var manager = new LoginManagement(host.App, host.Profile.Vault, host.Window);
        byte[] password = "password"u8.ToArray();
        LoginManagementFilter all = new("", "name", "");

        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, null, "alpha.test", "One", password));
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.OtherSpace, null, "http://beta.test", "Two", password));
        var first = Assert.Single(manager.List(host.Space, all).Records);
        Assert.Equal(host.Space, first.Owner);
        Assert.DoesNotContain("reused", first.Concerns);

        host.App.Send(new JoinSpace(host.Workspace, host.OtherSpace, host.Space));
        Assert.Equal(2, manager.List(host.OtherSpace, all with { Concern = "reused" }).Records.Count);
        var second = Assert.Single(manager.List(host.OtherSpace, all with { Search = " beta " }).Records);
        Assert.Contains("weak", second.Concerns);
        Assert.Contains("insecureSite", second.Concerns);
        var version = new LoginVaultRevision(second.Id, second.Owner, long.Parse(second.Revision, CultureInfo.InvariantCulture));

        Assert.Equal(LoginVaultStatus.Success, manager.Move(host.OtherSpace, [version], host.Space));
        Assert.Equal(LoginVaultStatus.StaleRevision, manager.Remove(host.OtherSpace, [version]));
        var moved = Assert.Single(manager.List(host.OtherSpace, all with { Search = "Two" }).Records);
        Assert.Equal(host.Space, moved.Owner);

        host.App.Send(new CloseWindow(host.Window));
        Assert.False(manager.List(host.Space, all).Available);
        Assert.Equal(LoginVaultStatus.StaleRevision, manager.RemoveUnreadable(host.Space));
    }

    [Fact]
    public void ManagedNotesAndAddedSitesStayWithTheRecordAndOnlyExactSitesFill() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var manager = new LoginManagement(host.App, host.Profile.Vault, host.Window);
        var password = "invented-alias-password"u8.ToArray();
        const string note = "invented-private-note";
        var alias = new CredentialOrigin("https", "other.test", 8443);
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, null, "first.test", "Test Login", password,
            new(note, "https://other.test:8443\nfirst.test\nhttps://other.test:8443")));

        var list = manager.List(host.Space, new("other.test", "name", ""));
        var record = Assert.Single(list.Records);
        Assert.True(record.HasNotes);
        Assert.Equal(new[] { alias.Spelling }, record.AdditionalSites);
        var json = new JsonSerializerOptions { TypeInfoResolver = new DefaultJsonTypeInfoResolver() };
        Assert.DoesNotContain(note, JsonSerializer.Serialize(list, json), StringComparison.Ordinal);
        var version = new LoginVaultRevision(record.Id, record.Owner, long.Parse(record.Revision, CultureInfo.InvariantCulture));
        Assert.Equal(LoginVaultStatus.Success, manager.Read(host.Space, version, (descriptor, _) => {
            Assert.Equal(note, descriptor.Notes);
            Assert.Equal(alias, Assert.Single(descriptor.Sites));
            return LoginVaultStatus.Success;
        }));

        var context = host.OpenPage(host.Space, alias);
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { FrameOrigin = alias, TopLevelOrigin = alias };
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out _));
        var differentPort = alias with { Port = 443 };
        context = host.Navigate(context, differentPort, "different-site");
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context, VaultLoginTarget,
            focus with { FrameOrigin = differentPort, TopLevelOrigin = differentPort }, out _));
    }

    [Fact]
    public void HostedPasswordManagementRequiresNativeVerificationForTheCurrentSpaceRequest() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var manager = new LoginManagement(host.App, host.Profile.Vault, host.Window);
        var owned = host.App.OpenHostedLogins(host.Window, Path.GetDirectoryName(host.Profile.FilePath)!);
        using var loginPage = owned.Page;
        var all = new LoginManagementFilter("", "name", "");
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, null, "locked.test", "Test Login", "invented"u8.ToArray()));
        host.App.Send(new SetSpaceAccess(host.Workspace, host.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.False(manager.List(host.Space, all).Available);

        var request = Guid.NewGuid();
        host.App.Send(new BeginUnlockingSpace(host.Workspace, host.Space, request));
        host.App.Send(new FinishUnlockingSpace(host.Space, request, Authenticated: true));
        Assert.False(manager.List(host.Space, all).Available);
        Assert.False(manager.AttestUnlock(host.Space, request));

        request = Guid.NewGuid();
        host.App.Send(new BeginUnlockingSpace(host.Workspace, host.Space, request));
        Assert.NotNull(manager.PendingUnlockName(host.Space, request));
        Assert.False(manager.AttestUnlock(host.OtherSpace, request));
        Assert.True(manager.AttestUnlock(host.Space, request));
        host.App.Send(new FinishUnlockingSpace(host.Space, request, Authenticated: true));
        var record = Assert.Single(manager.List(host.Space, all).Records);
        var version = new LoginVaultRevision(record.Id, record.Owner, long.Parse(record.Revision, CultureInfo.InvariantCulture));
        Assert.Equal(LoginVaultStatus.Success, manager.Read(host.Space, version, (_, _) => LoginVaultStatus.Success));

        host.App.Send(new LockSpace(host.Space));
        Assert.False(manager.List(host.Space, all).Available);
        Assert.Equal(LoginVaultStatus.StaleRevision, manager.Read(host.Space, version, (_, _) => LoginVaultStatus.Success));
    }

    [Fact]
    public void PasswordFilesReviewOnlyTheSelectedSpaceAndRequireAnUnchangedInventory() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var manager = new LoginManagement(host.App, host.Profile.Vault, host.Window);
        host.App.Send(new OpenTab(host.Workspace, host.Window, host.Space, Guid.NewGuid(),
            new TabContent(null, NativeView.Settings, null), TabPlacement.Current, null, Shows: true));
        Assert.True(manager.ShowsSettings());

        const string code = "otpauth://totp/Fixture?secret=JBSWY3DPEHPK3PXP";
        byte[] saved = "invented-saved-password"u8.ToArray();
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, null, "account.test", "fixture", saved));
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.OtherSpace, null, "other.test", "other", saved));
        host.App.Send(new JoinSpace(host.Workspace, host.OtherSpace, host.Space));

        var space = Assert.IsType<LoginFileSpace>(manager.FileSpace(host.Space, importing: true));
        var other = Assert.IsType<LoginFileSpace>(manager.FileSpace(host.OtherSpace, importing: true));
        var csv = Encoding.UTF8.GetBytes($"""
            name,url,username,password,note,otpauth
            Different,https://account.test,fixture,invented-replacement,,
            Repeated,https://account.test,FIXTURE,invented-replacement,,
            New,http://new.test,invented,another-invented-password,invented-private-note,{code}
            Rejected,not a website,broken,this-password-is-unused,,
            """);

        Assert.Null(manager.PreviewImport(host.Space, Guid.NewGuid(), csv));
        var review = Assert.IsType<LoginImportPreview>(manager.PreviewImport(space.Id, space.Profile, csv));
        Assert.Equal(space.Name, review.Destination);
        var conflict = Assert.Single(review.Accounts, account => account.HasSavedPassword);
        Assert.Equal(1, conflict.RepeatedRows);
        Assert.True(conflict.RequiresChoice);
        Assert.Null(conflict.SuggestedRow);
        Assert.Equal(4, Assert.Single(review.Warnings).Row);
        Assert.Equal(5, Assert.Single(review.Rejections).Row);
        var json = new JsonSerializerOptions { TypeInfoResolver = new DefaultJsonTypeInfoResolver() };
        string preview = JsonSerializer.Serialize(review, json);
        Assert.DoesNotContain("invented-replacement", preview, StringComparison.Ordinal);
        Assert.DoesNotContain("invented-private-note", preview, StringComparison.Ordinal);
        Assert.DoesNotContain(code, preview, StringComparison.Ordinal);

        Assert.Equal(LoginVaultStatus.Success, manager.Save(space.Id, null, "changed.test", "edited", saved));
        Assert.NotNull(manager.CommitImport(review.Id!.Value, [2, 4])?.Error);
        Assert.Equal(2, manager.List(space.Id, new("", "name", "")).OwnedCount);

        review = Assert.IsType<LoginImportPreview>(manager.PreviewImport(space.Id, space.Profile, csv));
        Assert.Equal(new LoginImportResult(1, 2, 1), manager.CommitImport(review.Id!.Value, [4]));
        Assert.Null(manager.CommitImport(review.Id.Value, [2]));
        var file = Assert.IsType<CredentialExportFile>(manager.Export(space.Id, space.Profile, []));
        string exported = Encoding.UTF8.GetString(file.Contents);
        var imported = Assert.Single(CredentialFile.Read(file.Contents).Credentials, row => row.Origin.Host == "new.test");
        Assert.Equal("another-invented-password", imported.Password);
        Assert.Equal("invented-private-note", imported.Note);
        Assert.Equal(code, imported.OneTimeCodeLink);
        Assert.Contains("invented-saved-password", exported, StringComparison.Ordinal);
        Assert.DoesNotContain("invented-replacement", exported, StringComparison.Ordinal);
        Assert.DoesNotContain("other.test", exported, StringComparison.Ordinal);

        var record = Assert.Single(manager.List(space.Id, new("new.test", "name", "")).Records);
        var version = new LoginVaultRevision(record.Id, record.Owner, long.Parse(record.Revision, CultureInfo.InvariantCulture));
        var chosen = Assert.IsType<CredentialExportFile>(manager.Export(space.Id, space.Profile, [version]));
        Assert.DoesNotContain("account.test", Encoding.UTF8.GetString(chosen.Contents), StringComparison.Ordinal);
        Assert.Null(manager.Export(other.Id, other.Profile, [version]));
        Assert.Null(manager.Export(space.Id, Guid.NewGuid(), []));

        review = Assert.IsType<LoginImportPreview>(manager.PreviewImport(other.Id, other.Profile, csv));
        host.App.Send(new SetSpaceAccess(host.Workspace, other.Id, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.Null(manager.CommitImport(review.Id!.Value, [2]));
        Assert.Null(manager.FileSpace(other.Id, importing: true));

        host.App.Send(new CloseWindow(host.Window));
        Assert.Null(manager.FileSpace(space.Id, importing: true));
        Assert.Null(manager.Export(space.Id, space.Profile, []));
    }

    [Fact]
    public void PasswordImportComparisonBorrowsOnlyTheReviewedAccountAndSavedRevision() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var manager = new LoginManagement(host.App, host.Profile.Vault, host.Window);
        host.App.Send(new OpenTab(host.Workspace, host.Window, host.Space, Guid.NewGuid(),
            new TabContent(null, NativeView.Settings, null), TabPlacement.Current, null, Shows: true));
        byte[] saved = "invented-current"u8.ToArray();
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, null, "account.test", "fixture", saved));
        var space = Assert.IsType<LoginFileSpace>(manager.FileSpace(host.Space, importing: true));
        byte[] csv = """
            url,username,password
            https://account.test,fixture,invented-first
            https://account.test,fixture,invented-second
            https://account.test,fixture,invented-first
            https://different.test,fixture,invented-unrelated
            """u8.ToArray();
        var preview = Assert.IsType<LoginImportPreview>(manager.PreviewImport(space.Id, space.Profile, csv));
        Guid review = preview.Id!.Value;
        var values = new List<(int Index, int Count, string Value)>();
        LoginVaultStatus Show(int index, int count, ReadOnlySpan<byte> password) {
            values.Add((index, count, Encoding.UTF8.GetString(password)));
            return LoginVaultStatus.Success;
        }

        Assert.Equal(LoginVaultStatus.NoOffer, manager.CompareImport(Guid.NewGuid(), 2, Show));
        Assert.Equal(LoginVaultStatus.NoOffer, manager.CompareImport(review, 3, Show));
        Assert.Empty(values);
        Assert.Equal(LoginVaultStatus.Success, manager.CompareImport(review, 2, Show));
        Assert.Equal([(0, 2, "invented-current"), (1, 2, "invented-first"), (2, 2, "invented-second")], values);
        values.Clear();

        var record = Assert.Single(manager.List(space.Id, new("", "name", "")).Records);
        var revision = new LoginVaultRevision(record.Id, record.Owner, long.Parse(record.Revision, CultureInfo.InvariantCulture));
        Assert.Equal(LoginVaultStatus.Success, manager.Save(space.Id, revision, "account.test", "fixture", "invented-edited"u8.ToArray()));
        Assert.Equal(LoginVaultStatus.StaleRevision, manager.CompareImport(review, 2, Show));
        Assert.Empty(values);

        preview = Assert.IsType<LoginImportPreview>(manager.PreviewImport(space.Id, space.Profile, csv));
        host.App.Send(new SetSpaceAccess(host.Workspace, space.Id, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.Equal(LoginVaultStatus.NoOffer, manager.CompareImport(preview.Id!.Value, 2, Show));
        manager.CancelImport();
        Assert.Equal(LoginVaultStatus.NoOffer, manager.CompareImport(preview.Id.Value, 2, Show));
        Assert.Empty(values);
    }

    #endregion
}

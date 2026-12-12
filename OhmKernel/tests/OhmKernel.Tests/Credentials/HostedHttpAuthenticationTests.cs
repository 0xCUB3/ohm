using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Actions - Native HTTP authentication

    [Fact]
    public void HttpAuthenticationSavesOnlyAfterSuccessAndOnlyReusesItsExactProtectionSpace() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        using var authentication = new HostedHttpAuthentication(host.App, host.Profile.Vault, host.Window);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var challenge = new HttpAuthenticationChallenge(context.PageId, VaultLoginOrigin, new(AuthenticationScheme.Basic, "fixture"));

        Assert.NotNull(authentication.Begin(challenge, retry: false, NoHttpCredential));
        authentication.Submit(context.PageId, "Fixture user", "rejected-fixture-password"u8, save: true);
        authentication.Finish(context.PageId, succeeded: false);
        Assert.Empty(host.Profile.Vault.Inventory([host.Space]).Entries);

        Assert.NotNull(authentication.Begin(challenge, retry: true, NoHttpCredential));
        authentication.Submit(context.PageId, "Fixture user", "unsaved-fixture-password"u8, save: false);
        authentication.Finish(context.PageId, succeeded: true);
        Assert.Empty(host.Profile.Vault.Inventory([host.Space]).Entries);

        Assert.NotNull(authentication.Begin(challenge, retry: true, NoHttpCredential));
        authentication.Submit(context.PageId, "Fixture user", "accepted-fixture-password"u8, save: true);
        authentication.Finish(context.PageId, succeeded: true);
        var entry = Assert.Single(host.Profile.Vault.Inventory([host.Space]).Entries);
        Assert.True(entry.Descriptor?.MatchesProtectionSpace(VaultLoginOrigin, challenge.ProtectionSpace));
        Assert.False(entry.Descriptor?.Fills(VaultLoginOrigin));
        Assert.False(entry.Descriptor?.SupportsOneTimeCodes);
        var manager = new LoginManagement(host.App, host.Profile.Vault, host.Window);
        const string setup = "otpauth://totp/Fixture?secret=JBSWY3DPEHPK3PXP";
        Assert.Equal(LoginVaultStatus.NoOffer, manager.ReadCode(host.Space, entry.Version, setup,
            (_, _, _) => throw new InvalidOperationException("HTTP authentication must not preview a one-time code.")));

        int delivered = 0;
        Assert.NotNull(authentication.Begin(challenge, retry: false, (username, password) => {
            Assert.Equal("Fixture user", username);
            Assert.True(password.SequenceEqual("accepted-fixture-password"u8));
            delivered++;
            return LoginVaultStatus.Success;
        }));
        Assert.Equal(1, delivered);
        Assert.NotNull(authentication.Begin(challenge, retry: true, NoHttpCredential));
        Assert.NotNull(authentication.Begin(challenge with { ProtectionSpace = new(AuthenticationScheme.Basic, "other") },
            retry: false, NoHttpCredential));
        Assert.NotNull(authentication.Begin(challenge with { ProtectionSpace = new(AuthenticationScheme.Digest, "fixture") },
            retry: false, NoHttpCredential));
        Assert.NotNull(authentication.Begin(challenge with { Origin = VaultLoginOrigin with { Port = 8443 } },
            retry: false, NoHttpCredential));
        Assert.Null(authentication.Begin(challenge with { Origin = VaultLoginOrigin with { Scheme = "http", Port = 80 } },
            retry: false, NoHttpCredential));
    }

    [Fact]
    public void HttpAuthenticationCannotMoveAVaultAttemptAcrossSpaceBoundaries() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        using var authentication = new HostedHttpAuthentication(host.App, host.Profile.Vault, host.Window);
        var origin = host.OpenPage(host.Space, VaultLoginOrigin);
        var challenge = new HttpAuthenticationChallenge(origin.PageId, VaultLoginOrigin, new(AuthenticationScheme.Basic, "fixture"));
        Assert.NotNull(authentication.Begin(challenge, retry: false, NoHttpCredential));
        authentication.Submit(origin.PageId, "Fixture user", "invented-password"u8, save: true);
        var other = host.OpenPage(host.OtherSpace, VaultLoginOrigin);
        authentication.Finish(origin.PageId, succeeded: true);
        Assert.Empty(host.Profile.Vault.Inventory([host.Space, host.OtherSpace]).Entries);

        var descriptor = new LoginVaultDescriptor(VaultLoginOrigin, "Fixture user", null, 0, 0, null, null,
            HttpAuthentication: challenge.ProtectionSpace);
        Assert.Equal(LoginVaultStatus.Success, host.Profile.Vault.Create(host.Space, descriptor, "invented-password"u8.ToArray()).Status);
        Assert.NotNull(authentication.Begin(challenge with { Page = other.PageId }, retry: false, NoHttpCredential));
        Assert.Null(authentication.Begin(challenge, retry: false, NoHttpCredential));
        host.App.Send(new ShowSpace(host.Window, host.Space));
        host.App.Send(new SetSpaceAccess(host.Workspace, host.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        TestGrants.Unlock(host.App.Send, host.Workspace, host.Space);
        Assert.Null(authentication.Begin(challenge, retry: false, NoHttpCredential));

        using var privateHost = new LoginPageTestHost(WorkspaceKind.Private);
        using var privateAuthentication = new HostedHttpAuthentication(privateHost.App, privateHost.Profile.Vault, privateHost.Window);
        var privatePage = privateHost.OpenPage(privateHost.Space, VaultLoginOrigin);
        Assert.Equal(LoginVaultStatus.Success,
            privateHost.Profile.Vault.Create(privateHost.Space, descriptor, "invented-password"u8.ToArray()).Status);
        Assert.Null(privateAuthentication.Begin(challenge with { Page = privatePage.PageId }, retry: false, NoHttpCredential));
    }

    private static LoginVaultStatus NoHttpCredential(string username, ReadOnlySpan<byte> password) =>
        throw new InvalidOperationException("The vault delivered a credential to an ineligible challenge.");

    #endregion
}

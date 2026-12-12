using System.Text.Json;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Actions - Hosted payment cards

    [Fact]
    public void HostedCardCaptureAndFillStayOnTheAuthorizedDocumentAndExcludeTheSecurityCode() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var vault = host.Profile.Vault;
        var cards = new HostedCardSession(host.App, vault, host.Window, new(host.App, vault, host.Window));
        var page = host.OpenPage(host.Space, VaultLoginOrigin);
        var body = """
            {
                "version": 2, "event": "username", "trusted": true, "formID": "checkout", "readingID": 1,
                "fields": [
                    { "index": 0, "type": "text", "autocomplete": "section-first cc-number", "visible": true, "entered": true },
                    { "index": 1, "type": "text", "autocomplete": "section-first cc-exp", "visible": true, "entered": true },
                    { "index": 2, "type": "text", "autocomplete": "section-first cc-csc", "visible": true, "entered": true },
                    { "index": 3, "type": "text", "autocomplete": "section-second cc-number", "visible": true },
                    { "index": 4, "type": "text", "autocomplete": "section-second cc-exp", "visible": true }
                ],
                "values": { "0": "4242 4242 4242 4242", "1": "08/29", "2": "123" },
                "submission": { "trigger": "submit", "inForm": true, "label": "Continue" }
            }
            """u8.ToArray();
        using var json = JsonDocument.Parse(body);
        var report = new LoginPageReport(json.RootElement, body);
        var facts = Assert.IsType<CredentialFormFacts>(report.Facts(page.Frame));

        Assert.False(cards.Capture(page with { HasTrustedInput = false }, facts, report));
        Assert.True(cards.Capture(page, facts, report));
        var save = Assert.IsType<CardChoice>(cards.SaveOffer(page));
        Assert.DoesNotContain("4242424242424242", save.Detail, StringComparison.Ordinal);
        Assert.Equal(LoginVaultStatus.Success, cards.Save(page, save.Handle, dismiss: false));
        Assert.False(cards.Capture(page, facts, report));

        var reopened = host.Profile.Reopen();
        Assert.Equal(LoginVaultStatus.Success, reopened.ReadCards(out var summaries));
        var summary = Assert.Single(summaries);
        Assert.Equal("4242", summary.LastFour);
        Assert.Equal(LoginVaultStatus.Success, reopened.ReadCard(summary.Id, summary.Revision, out var record));
        var card = Assert.IsType<CardRecord>(record);
        Assert.Null(card.SecurityCode);
        Assert.Equal(LoginVaultStatus.BadRecord, vault.SaveCard(card with { Number = "4242424242424243" }, summary.Revision));
        var billing = new AddressRecord(Guid.NewGuid(), "Fixture", "", "", "", "", ["12 Imaginary Lane"], "Example City",
            "", "00000", "US", "", "");
        Assert.Equal(LoginVaultStatus.StaleRevision, vault.SaveCard(card with { BillingAddressId = billing.Id }, summary.Revision));
        Assert.Equal(LoginVaultStatus.Success, vault.SaveAddress(billing, 0));
        Assert.Equal(LoginVaultStatus.Success, vault.SaveCard(card with { BillingAddressId = billing.Id }, summary.Revision));
        Assert.Equal(LoginVaultStatus.Success, reopened.ReadCard(summary.Id, summary.Revision + 1, out record));
        Assert.Equal(billing.Id, record?.BillingAddressId);
        Assert.Equal(LoginVaultStatus.Success, reopened.ReadAddresses(out var addresses));
        Assert.Equal(billing.Id, Assert.Single(addresses).Record.Id);

        var other = host.OpenPage(host.OtherSpace, VaultLoginOrigin);
        var focus = facts with { Event = CredentialCaptureEvent.Focus, FocusedField = 0 };
        var target = Assert.IsType<LoginFormTarget>(report.Target);
        Assert.Empty(cards.OfferFill(other with { HasTrustedInput = false }, target, focus));
        var offered = Assert.Single(cards.OfferFill(other, target, focus));
        Assert.DoesNotContain(card.Number, offered.Detail, StringComparison.Ordinal);
        Assert.Equal(LoginVaultStatus.StaleRevision, cards.Fill(other, offered.Handle, verified: false, UnexpectedFill));

        offered = Assert.Single(cards.OfferFill(other, target, focus));
        var navigated = host.Navigate(other, VaultLoginOrigin, "after-card-consent");
        Assert.Equal(LoginVaultStatus.StaleRevision, cards.Fill(navigated, offered.Handle, verified: true, UnexpectedFill));

        offered = Assert.Single(cards.OfferFill(navigated, target, focus));
        Assert.Equal(LoginVaultStatus.Success, vault.SaveCard(card with { Cardholder = "Edited fixture", BillingAddressId = billing.Id },
            summary.Revision + 1));
        Assert.Equal(LoginVaultStatus.StaleRevision, cards.Fill(navigated, offered.Handle, verified: true, UnexpectedFill));

        offered = Assert.Single(cards.OfferFill(navigated, target, focus));
        Assert.Equal(LoginVaultStatus.Success, cards.Fill(navigated, offered.Handle, verified: true, (form, focused, values) => {
            Assert.Equal(target, form);
            Assert.Equal(0, focused);
            Assert.Equal(new[] { 0, 1 }, values.Select(value => value.Field));
            Assert.Equal(card.Number, values[0].Value);
            return LoginVaultStatus.Success;
        }));
        Assert.Equal(LoginVaultStatus.StaleRevision, cards.Fill(navigated, offered.Handle, verified: true, UnexpectedFill));

        using var privateHost = new LoginPageTestHost(WorkspaceKind.Private);
        var privateCards = new HostedCardSession(privateHost.App, vault, privateHost.Window, new(privateHost.App, vault, privateHost.Window));
        var privatePage = privateHost.OpenPage(privateHost.Space, VaultLoginOrigin);
        Assert.Empty(privateCards.OfferFill(privatePage, target, focus));
        Assert.False(privateCards.Capture(privatePage, facts, report));

        static LoginVaultStatus UnexpectedFill(LoginFormTarget form, int focused, IReadOnlyList<AutofillValue> values) =>
            throw new InvalidOperationException("Unauthorized card fill reached the native sink.");
    }

    #endregion
}

using System.Globalization;
using System.Text;
using System.Text.Json;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Static Variables

    private static readonly CredentialOrigin VaultLoginOrigin = new("https", "login.example", 443);
    private static readonly LoginFormTarget VaultLoginTarget = new("form-1", 1);
    private static readonly FormField VaultUsername = new(0, FormInputType.Text, "username", "", "", "", "",
        true, true, true, null, null, null, "", []);
    private static readonly FormField VaultPassword = new(1, FormInputType.Password, "current-password", "", "", "", "",
        true, true, true, null, null, null, "", []);

    #endregion

    #region Actions - Page vault

    [Fact]
    public void NativeBridgeReportDecodesEscapedLoginValuesOnlyForTheVaultAndFillSink() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var body = """
            {
                "version": 2, "event": "submit", "trusted": true, "formID": "form-1", "readingID": 1,
                "fields": [
                    { "index": 0, "type": "text", "autocomplete": "username", "visible": true, "hasValue": true, "entered": true },
                    { "index": 1, "type": "password", "autocomplete": "current-password", "visible": true, "hasValue": true, "entered": true }
                ],
                "values": { "0": "Test Login", "1": "invented\"\u00e9tude", "2": "ignored" },
                "submission": { "trigger": "submit", "inForm": true, "label": "Sign in" }
            }
            """u8.ToArray();
        using var json = JsonDocument.Parse(body);
        var report = new LoginPageReport(json.RootElement, body);
        var target = Assert.IsType<LoginFormTarget>(report.Target);
        var facts = Assert.IsType<CredentialFormFacts>(report.Facts(context.Frame));

        Assert.Equal(LoginVaultStatus.Success, report.Capture(host.Session, context, target, facts));
        var signInFinished = LoginFacts(CredentialCaptureEvent.DocumentState);
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferSave(context, signInFinished, out var save));
        var confirmation = Assert.IsType<LoginSaveOffer>(save);
        Assert.Equal("T••••", confirmation.AccountHint);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Save(context, signInFinished, confirmation.Handle));

        var focus = LoginFacts(CredentialCaptureEvent.Focus);
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, target, focus, out var fill));
        var choice = Assert.Single(Assert.IsType<LoginFillOffer>(fill).Suggestions);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, target, focus, choice.Handle, (_, _, _, user, password, _) => {
            Assert.Equal("Test Login", user);
            Assert.True(password.SequenceEqual("invented\"étude"u8));
            return LoginVaultStatus.Success;
        }));
    }

    [Fact]
    public void NativeSaveNeedsACompletedSignInAndFillRevalidatesDocumentAndReading() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var focus = LoginFacts(CredentialCaptureEvent.Focus);
        var submit = LoginFacts(CredentialCaptureEvent.Submit);
        var completed = LoginFacts(CredentialCaptureEvent.DocumentState);

        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.Capture(context with { HasTrustedInput = false }, VaultLoginTarget, submit,
            SyntheticLoginValue));
        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferSave(context, completed with { HasVisiblePasswordField = true }, out _));
        Assert.False(File.Exists(host.Profile.FilePath));
        host.Session.NavigationStarted();
        context = host.Navigate(context, VaultLoginOrigin, "document-after-sign-in");
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferSave(context, completed, out var save));
        var confirmation = Assert.IsType<LoginSaveOffer>(save);
        Assert.Equal(VaultLoginOrigin.Spelling, confirmation.Origin);
        Assert.Equal(host.Space, confirmation.SpaceId);
        Assert.Equal("T••••", confirmation.AccountHint);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Save(context, completed, confirmation.Handle));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Save(context, completed, confirmation.Handle));

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var first));
        var firstHandle = Assert.Single(Assert.IsType<LoginFillOffer>(first).Suggestions).Handle;
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(context, VaultLoginTarget with { ReadingId = 2 }, focus, firstHandle,
            MustNotDeliver));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var second));
        var secondHandle = Assert.Single(Assert.IsType<LoginFillOffer>(second).Suggestions).Handle;
        var anotherDocument = context with { Frame = context.Frame with { Id = "unrelated-document" } };
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(anotherDocument, VaultLoginTarget, focus, secondHandle, MustNotDeliver));

        var hiddenUsername = focus with { Fields = [VaultUsername with { IsVisible = false }, VaultPassword] };
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, hiddenUsername, out var offered));
        var suggestion = Assert.Single(Assert.IsType<LoginFillOffer>(offered).Suggestions);
        Assert.Equal(VaultLoginOrigin.Spelling, suggestion.Label);
        Assert.Equal("T••••", suggestion.AccountHint);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, hiddenUsername, suggestion.Handle,
            (_, _, fields, username, password, _) => {
                Assert.Null(fields.Username);
                Assert.Equal(1, fields.Password);
                Assert.Equal("Test Login", username);
                Assert.True(password.SequenceEqual("invented-login-password"u8));
                return LoginVaultStatus.Success;
            }));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(context, VaultLoginTarget, focus, suggestion.Handle, MustNotDeliver));

        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferSave(context, completed, out _));
        var offPort = VaultLoginOrigin with { Port = 8443 };
        var offOrigin = host.Navigate(context, offPort, "other-origin-document");
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(offOrigin, VaultLoginTarget,
            focus with { FrameOrigin = offPort, TopLevelOrigin = offPort }, out _));
    }

    [Theory]
    [InlineData(1, 30, "GEZD GNBV GY3T QOJQ GEZD GNBV GY3T QOJQ")]
    [InlineData(6, 60, "otpauth://totp/Fixture:Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&period=60")]
    public void CodeOffersDeliverOnlyToTheCurrentTrustedReading(int count, int period, string setup) {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var manager = new LoginManagement(host.App, host.Profile.Vault, host.Window);
        var password = "invented-password"u8.ToArray();
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, null, VaultLoginOrigin.Spelling, "No code", password));
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, null, VaultLoginOrigin.Spelling, "Fixture", password));
        var saved = Assert.Single(manager.List(host.Space, new("Fixture", "name", "")).Records);
        var oldRevision = new LoginVaultRevision(saved.Id, saved.Owner, long.Parse(saved.Revision, CultureInfo.InvariantCulture));

        var details = new LoginEditorDetails("", "", setup);
        Assert.Equal(LoginVaultStatus.BadRecord, manager.Save(host.Space, oldRevision, VaultLoginOrigin.Spelling, "Fixture",
            password, details with { CodeChange = "not a key" }));
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, oldRevision, VaultLoginOrigin.Spelling, "Fixture", password, details));
        var account = Assert.Single(manager.List(host.Space, new("Fixture", "name", "")).Records);
        Assert.True(account.HasCode);
        var version = oldRevision with { Revision = oldRevision.Revision + 1 };
        var fields = Enumerable.Range(0, count).Select(index => VaultUsername with {
            Index = index,
            Autocomplete = "one-time-code",
            MaxLength = count == 1 ? null : 1,
        }).ToArray();
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = fields, FocusedField = 0 };
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context with { HasTrustedInput = false }, VaultLoginTarget, focus, out _));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context with { HasPrivateCredentialChannel = false }, VaultLoginTarget, focus, out _));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var offer));
        Assert.True(offer!.FillsCode);
        var choice = Assert.Single(offer.Suggestions);
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(context with { HasTrustedInput = false },
            VaultLoginTarget, focus, choice.Handle, MustNotDeliver));

        Assert.Equal(LoginVaultStatus.StaleRevision, manager.ReadCode(host.OtherSpace, version, null,
            (_, _, _) => throw new InvalidOperationException("Another Space must not read this code.")));
        string? currentCode = null;
        Assert.Equal(LoginVaultStatus.Success, manager.ReadCode(host.Space, version, null, (reading, _, seconds) => {
            Assert.NotNull(reading);
            Assert.Equal(period, seconds);
            Assert.Equal(period, reading.ValidUntil - reading.ValidFrom);
            currentCode = reading.Code;
            return LoginVaultStatus.Success;
        }));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out offer));
        choice = Assert.Single(offer!.Suggestions);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle,
            (_, _, fill, username, secret, revision) => {
                Assert.Equal(Enumerable.Range(0, count), fill.CodeFields!.Fields);
                Assert.Empty(username);
                Assert.Null(revision);
                Assert.Equal(currentCode, Encoding.ASCII.GetString(secret));
                return LoginVaultStatus.Success;
            }));

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out offer));
        choice = Assert.Single(offer!.Suggestions);
        Assert.Equal(LoginVaultStatus.Success, manager.Save(host.Space, version, VaultLoginOrigin.Spelling, "Fixture",
            password, details with { CodeChange = "" }));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle, MustNotDeliver));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context, VaultLoginTarget, focus, out _));
    }

    [Fact]
    public void CodeDeliveryUsesTheNewPeriodWhenTheVaultReadCrossesTheBoundary() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var page = host.OpenPage(host.Space, VaultLoginOrigin);
        host.Clock.Now += TimeSpan.FromSeconds(29);
        bool advanceOnRead = false;
        using var profile = new LoginVaultProfile(() => {
            if (advanceOnRead) host.Clock.Now += TimeSpan.FromSeconds(2);
        });
        using var session = new LoginPageSession(host.App, profile.Vault, host.Window);
        const string link = "otpauth://totp/Fixture?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
        var descriptor = new LoginVaultDescriptor(VaultLoginOrigin, "Fixture", null, 0, 0, null, null, OneTimeCodeLink: link);
        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Create(host.Space, descriptor, "invented-password"u8.ToArray()).Status);
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with {
            Fields = [VaultUsername with { Autocomplete = "one-time-code" }],
            FocusedField = 0,
        };
        Assert.Equal(LoginVaultStatus.Success, session.OfferFill(page, VaultLoginTarget, focus, out var offer));
        var handle = Assert.Single(offer!.Suggestions).Handle;
        var setup = Assert.IsType<OneTimeCodeSetup>(OneTimeCodeSetup.Read(link).Setup);
        var before = setup.ReadingAt(host.Clock.Now.ToUnixTimeSeconds());

        advanceOnRead = true;
        Assert.Equal(LoginVaultStatus.Success, session.Fill(page, VaultLoginTarget, focus, handle, (_, _, _, _, code, _) => {
            var after = setup.ReadingAt(host.Clock.Now.ToUnixTimeSeconds());
            Assert.Equal(before.ValidUntil, after.ValidFrom);
            Assert.Equal(after.Code, Encoding.ASCII.GetString(code));
            return LoginVaultStatus.Success;
        }));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ConfirmedLoginFillRecordsUseWithoutInvalidatingAnOpenEdit(bool usernameStep) {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var saved = new LoginVaultDescriptor(VaultLoginOrigin, "Test Login", null, 0, 0, null, null);
        Assert.Equal(LoginVaultStatus.Success, host.Profile.Vault.Create(host.Space, saved, "invented"u8.ToArray()).Status);
        var original = Assert.Single(host.Profile.Vault.Inventory([host.Space]).Entries);
        var focus = LoginFacts(CredentialCaptureEvent.Focus);
        if (usernameStep) focus = focus with { Fields = [VaultUsername], FocusedField = 0 };

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        var choice = Assert.Single(shown!.Suggestions);
        LoginVaultRevision? delivered = null;
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle,
            (_, _, _, _, password, revision) => {
                Assert.Equal(usernameStep, password.IsEmpty);
                delivered = revision;
                return LoginVaultStatus.Success;
            }));

        Assert.Equal(original.Version, delivered);
        Assert.Equal(original, Assert.Single(host.Profile.Vault.Inventory([host.Space]).Entries));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.ConfirmFill(context with { IsForeground = false }, original.Version));
        Assert.Equal(LoginVaultStatus.Success, host.Session.ConfirmFill(context, original.Version));
        var used = Assert.Single(host.Profile.Vault.Inventory([host.Space]).Entries);
        Assert.True(used.Descriptor?.LastUsedAt > 0);
        Assert.Equal(saved with { LastUsedAt = used.Descriptor!.LastUsedAt }, used.Descriptor);
        Assert.Equal(LoginVaultStatus.Success, host.Profile.Vault.Edit(original.Version, [host.Space],
            (descriptor, _) => descriptor with { Notes = "Edited after the fill" }, "invented"u8.ToArray()));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.ConfirmFill(context, original.Version));

        var edited = Assert.Single(host.Profile.Vault.Inventory([host.Space]).Entries);
        Assert.Equal(original.Version with { Revision = original.Version.Revision + 1 }, edited.Version);
        Assert.Equal(used.Descriptor with { Notes = "Edited after the fill" }, edited.Descriptor);
    }

    [Fact]
    public void APasswordChangeWithoutAUsernameDoesNotGuessBetweenMatchingAccounts() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var saved = new LoginVaultDescriptor(VaultLoginOrigin, "Test Login", null, 0, 0, null, null);
        Assert.Equal(LoginVaultStatus.Success, host.Profile.Vault.Create(host.Space, saved, "invented-old"u8.ToArray()).Status);
        Assert.Equal(LoginVaultStatus.Success, host.Profile.Vault.Create(host.Space, saved with { Username = "Test Other", LastUsedAt = 1 },
            "invented-old"u8.ToArray()).Status);
        var change = LoginFacts(CredentialCaptureEvent.Submit) with {
            Fields = [VaultPassword with { Index = 0 }, VaultPassword with { Autocomplete = "new-password" }]
        };

        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.Capture(context, VaultLoginTarget, change,
            field => field == 0 ? "invented-old"u8 : "invented-new"u8));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferSave(context, LoginFacts(CredentialCaptureEvent.DocumentState), out _));
    }

    [Fact]
    public void NativeSaveUpdatesTheSameAccountAfterSeparateSteps() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var completed = LoginFacts(CredentialCaptureEvent.DocumentState);
        var signUp = LoginFacts(CredentialCaptureEvent.Submit) with {
            Fields = [VaultUsername, VaultPassword with { Autocomplete = "new-password" },
                VaultPassword with { Index = 2, Autocomplete = "new-password" }]
        };
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.Capture(context, VaultLoginTarget, signUp,
            field => field == 2 ? "different-confirmation"u8 : SyntheticLoginValue(field)));
        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, signUp, SyntheticLoginValue));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferSave(context, completed, out var first));
        Assert.False(Assert.IsType<LoginSaveOffer>(first).Updates);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Save(context, completed, first!.Handle));

        var usernameStep = LoginFacts(CredentialCaptureEvent.Username) with { Fields = [VaultUsername] };
        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, usernameStep, SyntheticLoginValue));
        host.Session.NavigationStarted();
        context = host.Navigate(context, VaultLoginOrigin, "password-step");
        var passwordStep = LoginFacts(CredentialCaptureEvent.Submit) with { Fields = [VaultPassword with { Index = 0 }] };
        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, passwordStep, _ => "invented-login-password"u8));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferSave(context, completed, out _));

        var change = signUp with {
            Fields = [VaultPassword with { Index = 0 }, signUp.Fields[1], signUp.Fields[2]]
        };
        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, change,
            field => field == 0 ? "invented-login-password"u8 : "invented-changed-password"u8));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferSave(context, completed, out var second));
        Assert.True(Assert.IsType<LoginSaveOffer>(second).Updates);
        var original = Assert.Single(host.Profile.Vault.Inventory([host.Space]).Entries);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Save(context, completed, second!.Handle));
        var updated = Assert.Single(host.Profile.Vault.Inventory([host.Space]).Entries);
        Assert.Equal(original.Version.Id, updated.Version.Id);
        Assert.Equal(original.Version.Revision + 1, updated.Version.Revision);
        Assert.Equal(LoginVaultStatus.Success, host.Profile.Vault.Read(updated.Version, (_, password) => {
            Assert.True(password.SequenceEqual("invented-changed-password"u8));
            return LoginVaultStatus.Success;
        }));
    }

    [Fact]
    public void DeferredNativeSaveNeedsTheOriginalPageAndNeverSaveBlocksFurtherCaptures() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var submit = LoginFacts(CredentialCaptureEvent.Submit);
        var completed = LoginFacts(CredentialCaptureEvent.DocumentState);

        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferSave(context, completed, out var first));
        Assert.Equal(LoginVaultStatus.Success, host.Session.HoldSave(context, first!.Handle));
        Assert.True(host.Session.HoldsSave(context));
        Assert.False(host.Session.HoldsSave(context with { IsForeground = false }));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Save(context, completed, first.Handle));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.ReofferSave(context with { HasTrustedInput = false }, completed, out _));

        Assert.Equal(LoginVaultStatus.Success, host.Session.ReofferSave(context, completed, out var second));
        Assert.NotEqual(first.Handle, second!.Handle);
        Assert.Equal(LoginVaultStatus.Success, host.Session.NeverSave(context, second.Handle));
        Assert.False(host.Session.HoldsSave(context));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));
        Assert.Empty(host.Profile.Vault.Inventory([host.Space]).Entries);
    }

    [Fact]
    public void GenerationKeepsGroupedOfferWhenOptionalRecipeIsRejected() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var rules = "allowed: upper, lower, digit, [-]; " +
            string.Concat("abcdefghijklmnopqrstu".Select(character => $"required: [-{character}];"));
        var field = VaultPassword with { Autocomplete = "new-password", PasswordRules = rules };
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = [VaultUsername, field] };

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        var choice = Assert.Single(shown!.Suggestions);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle,
            (_, _, _, _, password, _) => {
                Assert.Equal((byte)'-', password[6]);
                Assert.Equal((byte)'-', password[13]);
                return LoginVaultStatus.Success;
            }));
    }

    [Fact]
    public void RandomGenerationReservesAnAllowedSymbol() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var field = VaultPassword with {
            Autocomplete = "new-password",
            PasswordRules = "required: upper; required: lower; required: digit; allowed: [-];"
        };
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = [VaultUsername, field] };

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        var random = Assert.IsType<LoginFillOffer>(shown).Suggestions[1];
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, focus, random.Handle,
            (_, _, _, _, password, _) => {
                Assert.Contains((byte)'-', password.ToArray());
                return LoginVaultStatus.Success;
            }));
    }

    [Fact]
    public void GenerationExtendsASmallAlphabetToItsShortestStrongLength() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var field = VaultPassword with { Autocomplete = "new-password", PasswordRules = "allowed: [abc]; maxlength: 32;" };
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = [VaultUsername, field] };

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        var choice = Assert.Single(Assert.IsType<LoginFillOffer>(shown).Suggestions);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle,
            (_, _, _, _, password, _) => {
                Assert.Equal(26, password.Length);
                Assert.All(password.ToArray(), character => Assert.Contains((char)character, "abc"));
                return LoginVaultStatus.Success;
            }));
    }

    [Fact]
    public void CancelledGenerationNeverDeliversAndConsumesTheOffer() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var field = VaultPassword with { Autocomplete = "new-password" };
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = [VaultUsername, field] };

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        var choice = Assert.IsType<LoginFillOffer>(shown).Suggestions[0];
        Assert.Equal(LoginVaultStatus.Cancelled, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle, MustNotDeliver,
            new CancellationToken(canceled: true)));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle, MustNotDeliver));
    }

    [Theory]
    [InlineData("allowed: [a]")]
    [InlineData("allowed: [ab]; maxlength: 20;")]
    public void GenerationDeclinesPredictableRecipes(string rules) {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var field = VaultPassword with { Autocomplete = "new-password", PasswordRules = rules };
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = [VaultUsername, field] };

        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        Assert.Null(shown);
    }

    [Fact]
    public void GenerationRespectsBothNewPasswordFields() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var primary = VaultPassword with { Autocomplete = "new-password", MinLength = 12, PasswordRules = "allowed: upper, lower, digit;" };
        var confirmation = primary with { Index = 2, MaxLength = 12, PasswordRules = "allowed: lower; required: [z];" };
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = [VaultUsername, primary, confirmation] };
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        var choice = Assert.Single(shown!.Suggestions);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, focus, choice.Handle,
            (_, _, target, _, password, _) => {
                Assert.Equal(new[] { 1, 2 }, target.GeneratedFields);
                Assert.Equal(12, password.Length);
                Assert.All(password.ToArray(), character => Assert.True(char.IsAsciiLetterLower((char)character)));
                Assert.Contains((byte)'z', password.ToArray());
                return LoginVaultStatus.Success;
            }));

        var conflicting = focus with { Fields = [VaultUsername, primary, confirmation with { MaxLength = 11 }] };
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context, VaultLoginTarget, conflicting, out _));
    }

    [Fact]
    public void GeneratedPasswordUsesTheFocusedReadingAndOnlyGoesToItsNativeSink() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var field = VaultPassword with {
            Autocomplete = "new-password",
            MinLength = 12,
            MaxLength = 12,
            PasswordRules = "required: upper; required: lower; required: digit; allowed: [!]; max-consecutive: 1;"
        };
        var focus = LoginFacts(CredentialCaptureEvent.Focus) with { Fields = [VaultUsername, field, field with { Index = 2 }] };
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var shown));
        var choice = Assert.Single(shown!.Suggestions);
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(context, VaultLoginTarget with { ReadingId = 2 }, focus,
            choice.Handle, MustNotDeliver));

        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var current));
        var handle = Assert.Single(current!.Suggestions).Handle;
        Assert.Equal(LoginVaultStatus.Success, host.Session.Fill(context, VaultLoginTarget, focus, handle, (_, _, target, user, password, _) => {
            Assert.Equal(new[] { 1, 2 }, target.GeneratedFields);
            Assert.Empty(user);
            string generated = System.Text.Encoding.ASCII.GetString(password);
            Assert.Equal(12, generated.Length);
            Assert.All(generated, value => Assert.True(char.IsAsciiLetterOrDigit(value) || value == '!'));
            Assert.Contains(generated, char.IsAsciiLetterLower);
            Assert.Contains(generated, char.IsAsciiLetterUpper);
            Assert.Contains(generated, char.IsAsciiDigit);
            Assert.DoesNotContain(generated.Zip(generated.Skip(1)), pair => pair.First == pair.Second);
            return LoginVaultStatus.Success;
        }));
        Assert.Empty(host.Profile.Vault.Inventory([host.Space]).Entries);
    }

    [Fact]
    public void PrivateInactiveAndLockedSpacesCannotUseThePageVault() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        using var privateHost = new LoginPageTestHost(WorkspaceKind.Private);
        var focus = LoginFacts(CredentialCaptureEvent.Focus);
        var submit = LoginFacts(CredentialCaptureEvent.Submit);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var privateContext = privateHost.OpenPage(privateHost.Space, VaultLoginOrigin);
        var saved = new LoginVaultDescriptor(VaultLoginOrigin, "Test Login", null, 0, 0, null, null);
        Assert.Equal(LoginVaultStatus.Success, host.Profile.Vault.Create(host.Space, saved, "invented"u8.ToArray()).Status);
        Assert.Equal(LoginVaultStatus.Success, privateHost.Profile.Vault.Create(privateHost.Space, saved, "invented"u8.ToArray()).Status);

        Assert.Equal(LoginVaultStatus.NoOffer, privateHost.Session.OfferFill(privateContext, VaultLoginTarget, focus, out _));
        Assert.Equal(LoginVaultStatus.NoOffer, privateHost.Session.Capture(privateContext, VaultLoginTarget, submit, SyntheticLoginValue));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context with { IsForeground = false }, VaultLoginTarget, focus, out _));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context with { HasPrivateCredentialChannel = false }, VaultLoginTarget,
            focus, out _));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context with { PasswordsHandledElsewhere = true }, VaultLoginTarget, focus,
            out _));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context with { Frame = context.Frame with { IsMainFrame = false } },
            VaultLoginTarget, focus, out _));

        var otherContext = host.OpenPage(host.OtherSpace, VaultLoginOrigin);
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context, VaultLoginTarget, focus, out _));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(otherContext, VaultLoginTarget, focus, out _));
        host.App.Send(new ShowSpace(host.Window, host.Space));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(context, VaultLoginTarget, focus, out var offered));
        host.App.Send(new SetSpaceAccess(host.Workspace, host.Space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Fill(context, VaultLoginTarget, focus,
            Assert.Single(Assert.IsType<LoginFillOffer>(offered).Suggestions).Handle, MustNotDeliver));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));

        TestGrants.Unlock(host.App.Send, host.Workspace, host.Space);
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.OfferFill(context, VaultLoginTarget, focus, out _));
        var space = host.App.Workspace(host.Workspace).Current.KnownSpace(host.Space);
        var verified = context with { NativeSpaceGrants = new HashSet<SpaceAccessAssignment> { new(space.Id, space.OwnProfileId) } };
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferFill(verified, VaultLoginTarget, focus, out _));
    }

    [Fact]
    public void NeverSaveAndADisabledManagerAreRecheckedBeforeKeepingACandidate() {
        using var host = new LoginPageTestHost(WorkspaceKind.Persistent);
        var context = host.OpenPage(host.Space, VaultLoginOrigin);
        var submit = LoginFacts(CredentialCaptureEvent.Submit);
        var completed = LoginFacts(CredentialCaptureEvent.DocumentState);
        Assert.Equal(LoginVaultStatus.Success, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));
        Assert.Equal(LoginVaultStatus.Success, host.Session.OfferSave(context, completed, out var offered));
        var preferences = host.App.Workspace(host.Workspace).Current.KnownSpace(host.Space).Settings.CredentialPreferences;
        host.App.Send(new SetCredentialPreferences(host.Workspace, host.Space, preferences with { NeverSavedSites = [VaultLoginOrigin] }));
        Assert.Equal(LoginVaultStatus.StaleRevision, host.Session.Save(context, completed, Assert.IsType<LoginSaveOffer>(offered).Handle));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));
        host.App.Send(new SetCredentialPreferences(host.Workspace, host.Space, preferences with { IsEnabled = false }));
        Assert.Equal(LoginVaultStatus.NoOffer, host.Session.Capture(context, VaultLoginTarget, submit, SyntheticLoginValue));
        Assert.False(File.Exists(host.Profile.FilePath));
    }

    private static CredentialFormFacts LoginFacts(CredentialCaptureEvent kind) =>
        new(kind, VaultLoginOrigin, VaultLoginOrigin, true, true, [VaultUsername, VaultPassword], 1,
            new(SubmitTrigger.FormSubmit, true, ""), false, false, true, true);

    private static ReadOnlySpan<byte> SyntheticLoginValue(int field) =>
        field == 0 ? "Test Login"u8 : "invented-login-password"u8;

    private static LoginVaultStatus MustNotDeliver(LoginPageContext page, LoginFormTarget form, LoginFillFields fields,
        string username, ReadOnlySpan<byte> password, LoginVaultRevision? _) => throw new InvalidOperationException("No value should be delivered.");

    #endregion

    #region Types

    private sealed class LoginPageTestHost : IDisposable {
        #region Variables

        internal OhmApp App { get; }
        internal LoginVaultProfile Profile { get; } = new();
        internal Guid Workspace { get; }
        internal Guid Window { get; } = Guid.NewGuid();
        internal Guid Space { get; }
        internal Guid OtherSpace { get; }
        internal LoginPageSession Session { get; }
        internal TestClock Clock { get; } = new(new DateTimeOffset(2026, 11, 30, 12, 0, 0, TimeSpan.Zero));
        private readonly Engine engine;

        #endregion

        #region Constructors

        internal LoginPageTestHost(WorkspaceKind kind) {
            App = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows), Clock, new TestIds());
            engine = App.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
                new RecordingEngine().Run);
            Workspace = kind.IsPrivate ? TestWorkspaces.Opened(App.Send(new OpenWorkspace(kind, Seed: null)))
                : TestWorkspaces.Open(App, TwoSpaceSession(), kind);
            var spaces = App.Workspace(Workspace).Current.Spaces;
            Space = spaces[0].Id;
            OtherSpace = spaces.Count > 1 ? spaces[1].Id : Guid.Empty;
            foreach (var space in spaces) {
                var enabled = space.Settings.CredentialPreferences with { IsEnabled = true };
                App.Send(new SetCredentialPreferences(Workspace, space.Id, enabled));
            }
            App.Send(new OpenWindow(Window, Workspace, false, null, Space, [], RestoresTabs: true));
            Session = new(App, Profile.Vault, Window);
        }

        #endregion

        #region Actions - Pages

        internal LoginPageContext OpenPage(Guid space, CredentialOrigin origin) {
            App.Send(new ShowSpace(Window, space));
            var (_, pageId) = ShowNewTab(App, engine, Clock, Workspace, Window, space, origin.Spelling);
            return Navigate(new(Window, pageId, new("", true, "", "", 0, false, 0, 0), IsForeground: true,
                HasPrivateCredentialChannel: true, PasswordsHandledElsewhere: false, HasTrustedInput: true,
                new HashSet<SpaceAccessAssignment>()), origin, "first-document");
        }

        internal LoginPageContext Navigate(LoginPageContext context, CredentialOrigin origin, string documentId) {
            App.Report(engine, new NavigationCommitted(context.PageId, origin.Spelling, SameDocument: false));
            App.Report(engine, new PageStateChanged(context.PageId, Showing(origin.Spelling) with {
                Security = PageSecurityFacts.Unknown with { CryptographicScheme = true, ConnectionJudged = true }
            }));
            return context with { Frame = new(documentId, true, origin.Scheme, origin.Host, origin.Port, false, 0, 0) };
        }

        public void Dispose() {
            Session.Dispose();
            App.Dispose();
            Profile.Dispose();
        }

        #endregion
    }

    #endregion
}

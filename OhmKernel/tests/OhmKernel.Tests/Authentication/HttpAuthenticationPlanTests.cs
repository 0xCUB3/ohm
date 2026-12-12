using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed class HttpAuthenticationPlanTests {
    [Fact]
    public void FirstAttemptOnSecureOriginUsesStoredCredential() {
        using var app = new OhmApp(new(StorageDirectory: null, Platform: DevicePlatform.Desktop));

        var decision = app.Query(new HttpAuthenticationChallengePlan(
            AllowsCredentialSaving: true,
            IsSecureOrigin: true,
            PreviousFailureCount: 0,
            HasStoredCredential: true,
            AttemptedSameProtectionSpace: false));

        Assert.True(decision.UsesStoredCredential);
        Assert.False(decision.StoredCredentialRejected);
        Assert.True(decision.AllowsSaving);
    }

    [Fact]
    public void FailedAttemptMarksMatchingStoredCredentialRejected() {
        using var app = new OhmApp(new(StorageDirectory: null, Platform: DevicePlatform.Desktop));

        var decision = app.Query(new HttpAuthenticationChallengePlan(
            AllowsCredentialSaving: true,
            IsSecureOrigin: true,
            PreviousFailureCount: 1,
            HasStoredCredential: false,
            AttemptedSameProtectionSpace: true));

        Assert.False(decision.UsesStoredCredential);
        Assert.True(decision.StoredCredentialRejected);
        Assert.True(decision.AllowsSaving);
    }

    [Fact]
    public void InsecureOriginRefusesStoredFillAndSaving() {
        using var app = new OhmApp(new(StorageDirectory: null, Platform: DevicePlatform.Desktop));

        var challenge = app.Query(new HttpAuthenticationChallengePlan(
            AllowsCredentialSaving: true,
            IsSecureOrigin: false,
            PreviousFailureCount: 0,
            HasStoredCredential: true,
            AttemptedSameProtectionSpace: false));
        var save = app.Query(new HttpAuthenticationSavePlan(
            AllowsCredentialSaving: true,
            IsSecureOrigin: false,
            UserRequestedSave: true,
            MatchesRejectedAccount: true));

        Assert.False(challenge.UsesStoredCredential);
        Assert.False(challenge.AllowsSaving);
        Assert.False(save.ShouldSave);
        Assert.False(save.ReplacesRejectedCredential);
    }

    [Fact]
    public void SavePlanReplacesRejectedCredentialOnlyForSameUsername() {
        using var app = new OhmApp(new(StorageDirectory: null, Platform: DevicePlatform.Desktop));

        var sameAccount = app.Query(new HttpAuthenticationSavePlan(
            AllowsCredentialSaving: true,
            IsSecureOrigin: true,
            UserRequestedSave: true,
            MatchesRejectedAccount: true));
        var differentAccount = app.Query(new HttpAuthenticationSavePlan(
            AllowsCredentialSaving: true,
            IsSecureOrigin: true,
            UserRequestedSave: true,
            MatchesRejectedAccount: false));

        Assert.True(sameAccount.ShouldSave);
        Assert.True(sameAccount.ReplacesRejectedCredential);
        Assert.True(differentAccount.ShouldSave);
        Assert.False(differentAccount.ReplacesRejectedCredential);
    }
}

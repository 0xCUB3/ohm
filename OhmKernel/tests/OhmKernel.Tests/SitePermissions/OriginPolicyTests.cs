using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

public sealed class OriginPolicyTests {
    [Theory]
    [InlineData("https", "maps.example", true)]
    [InlineData("http", "localhost", true)]
    [InlineData("http", "127.0.0.1", true)]
    [InlineData("http", "::1", true)]
    [InlineData("http", "maps.example", false)]
    [InlineData("file", "localhost", false)]
    [InlineData("https", "", false)]
    public void PowerfulFeaturesNeedASecureContext(string scheme, string host, bool allowed) =>
        Assert.Equal(allowed, new SiteOrigin(scheme, host, 0).IsSecureContext);

    [Theory]
    [InlineData("https", false, "engine")]
    [InlineData("DATA", false, "engine")]
    [InlineData("blob", false, "engine")]
    [InlineData("javascript", true, "blocked")]
    [InlineData("file", false, "blocked")]
    [InlineData("file", true, "engine")]
    [InlineData("x-safari-http", false, "blocked")]
    [InlineData("x-safari-https", false, "blocked")]
    [InlineData("X-SAFARI-HTTPS", true, "blocked")]
    [InlineData("mailto", false, "handOff")]
    [InlineData("zoommtg", false, "handOff")]
    [InlineData(null, false, "engine")]
    public void SchemesAreKeptBlockedOrHandedOff(string? scheme, bool appInitiated, string expected) =>
        Assert.Equal(expected, UrlScheme.DispositionOf(scheme, appInitiated).Name);

    [Fact]
    public void WebLinksNeedHttpOrHttpsAndAHost() {
        Assert.True(new ExternalWebLink("HTTPS", "example.com").IsAccepted);
        Assert.True(new ExternalWebLink("http", "example.com").IsAccepted);
        Assert.False(new ExternalWebLink("https", "").IsAccepted);
        Assert.False(new ExternalWebLink("file", null).IsAccepted);
        Assert.False(new ExternalWebLink("javascript", "example.com").IsAccepted);
        Assert.False(new ExternalWebLink(null, "example.com").IsAccepted);
        Assert.False(new ExternalWebLink("https", new string('a', SiteOrigin.MaximumHostLength + 1)).IsAccepted);
    }

    [Fact]
    public void BasicDigestAndNtlmPromptThreeTimesAndProxiesKeepSystemHandling() {
        Assert.Equal(AuthenticationHandling.PromptForCredentials, new ChallengeHandling(AuthenticationMethod.HttpBasic, false, 2, false).Handling);
        Assert.Equal(AuthenticationHandling.Cancel, new ChallengeHandling(AuthenticationMethod.HttpDigest, false, 3, false).Handling);
        Assert.Equal(AuthenticationHandling.PromptForCredentials, new ChallengeHandling(AuthenticationMethod.HttpNtlm, false, 0, true).Handling);
        Assert.Equal(AuthenticationHandling.Cancel, new ChallengeHandling(AuthenticationMethod.HttpNtlm, false, 3, false).Handling);
        Assert.Equal(AuthenticationHandling.PerformDefaultHandling, new ChallengeHandling(AuthenticationMethod.HttpBasic, true, 0, false).Handling);
        Assert.Equal(AuthenticationHandling.PerformDefaultHandling, new ChallengeHandling(AuthenticationMethod.Other, false, 0, false).Handling);
    }

    [Fact]
    public void NegotiateIsTheSystemsOnlyOnAFirstAttemptItHoldsATicketFor() {
        Assert.Equal(AuthenticationHandling.PerformDefaultHandling, new ChallengeHandling(AuthenticationMethod.HttpNegotiate, false, 0, true).Handling);
        Assert.Equal(AuthenticationHandling.TryNextScheme, new ChallengeHandling(AuthenticationMethod.HttpNegotiate, false, 0, false).Handling);
        Assert.Equal(AuthenticationHandling.TryNextScheme, new ChallengeHandling(AuthenticationMethod.HttpNegotiate, false, 1, true).Handling);
        Assert.Equal(AuthenticationHandling.PerformDefaultHandling, new ChallengeHandling(AuthenticationMethod.HttpNegotiate, true, 0, false).Handling);
    }
}

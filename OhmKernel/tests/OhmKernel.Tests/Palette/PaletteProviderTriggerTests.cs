using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Actions - Provider Triggers

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ExistingPalettePreferencesKeepTheirPreviousSpaceTrigger(bool tabEnabled) {
        var (session, space) = PaletteSession([]);
        session["appPreferences"] = new JsonObject {
            ["palette"] = new JsonObject { ["searchesSitesWithTab"] = tabEnabled }
        };
        using var device = new TestDevice(session);
        var answer = device.Query(Asking(device, device.Open(space), "$yt cats"));
        Assert.Equal(tabEnabled, answer.Entry is PaletteProviderMove { Provider.BuiltIn: var provider } && provider == BuiltInSearchProvider.YouTube);
    }

    [Fact]
    public void IndependentTriggerChoicesPersistAcrossRelaunch() {
        var (session, space) = PaletteSession([]);
        byte[] saved;
        using (var device = new TestDevice(session)) {
            var preferences = AppPreferences.Default with {
                Palette = PalettePreferences.Default with {
                    SearchesSitesWithTab = true,
                    ProviderSpaceTrigger = SearchProviderSpaceTrigger.Off
                }
            };
            device.Send(new SetAppPreferences(device.Workspace, preferences));
            saved = device.Authority.Checkpoint().Read("core");
        }
        using var relaunched = new TestDevice(JsonNode.Parse(saved)!);
        var restored = relaunched.Authority.Current.AppPreferences!.Palette;
        Assert.True(restored.SearchesSitesWithTab);
        Assert.Equal(SearchProviderSpaceTrigger.Off, restored.ProviderSpaceTrigger);
        var window = relaunched.Open(space);
        Assert.Null(relaunched.Query(Asking(relaunched, window, "$yt cats")).Entry);
        Assert.IsType<PaletteProviderMove>(relaunched.Query(Asking(relaunched, window, "yt")).Tab.WithoutCompletion);
    }

    /// A reply belongs to the current request and cannot supply suggestions when the palette cannot ask.
    [Fact]
    public void AProviderReplyOnlyJoinsThePaletteThatWouldRequestIt() {
        var (session, spaceId) = PaletteSession([]);
        session["spaces"]![0]!["browsingPreferences"]!["searchSuggestionsEnabled"] = true;
        using var device = new TestDevice(session);
        var space = device.Authority.Current.Space(spaceId)!;
        var catalog = SearchCatalog.Starting(null, null) with { SuggestionsEnabled = true };
        var now = device.Clock.Now;
        Palette Capture(SpaceState? visible, bool isPrivate = false) =>
            new(visible, null, isPrivate, false, AppPreferences.Default, catalog, PaletteMemory.Starting(now), [], now);
        var question = new PaletteRankingInput("two words", [], [], [], Provider: null, Scope: null,
            AllowsCompletion: true, Pasteboard: null);
        var palette = Capture(space);
        var address = palette.Answer(question).SuggestionAddress;
        Assert.NotNull(address);
        var reply = new PaletteRemoteReply(address, ["another suggestion"]);
        var otherAddress = catalog.Providers.Select(provider => provider.Suggest(question.Text))
            .First(candidate => candidate is not null && candidate != address)!;

        Assert.Contains(palette.Answer(question, reply).Groups, group => group.Section == PaletteSection.SearchSuggestions);
        Assert.DoesNotContain(palette.Answer(question, reply with { Address = otherAddress }).Groups,
            group => group.Section == PaletteSection.SearchSuggestions);
        Assert.DoesNotContain(Capture(space, isPrivate: true).Answer(question, reply).Groups,
            group => group.Section == PaletteSection.SearchSuggestions);
        Assert.DoesNotContain(Capture(null).Answer(question, reply).Groups, group => group.Section == PaletteSection.SearchSuggestions);
        Assert.DoesNotContain(palette.Answer(question with { Scope = PaletteScope.History }, reply).Groups,
            group => group.Section == PaletteSection.SearchSuggestions);
    }

    #endregion
}

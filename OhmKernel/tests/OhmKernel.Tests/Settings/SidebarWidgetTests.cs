using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    #region Actions - Sidebar widgets

    [Fact]
    public void SidebarDeckKeepsItsSelectionUntilAnArrivalAndNeverShowsCardsInPrivate() {
        var first = new SidebarWidgetMedia(Guid.NewGuid(), "first", 1, "First", "Track 1", null, null,
            MediaPlaybackState.Playing, false, [MediaSessionAction.Play, MediaSessionAction.Pause], false);
        var second = first with { PageId = Guid.NewGuid(), Document = "second", Ordinal = 2, OwnerTitle = "Second" };
        var update = new SidebarWidgetUpdate(UpdateStep.Available, "New release", "2.0", "30", null, null, false, true);
        var query = new SidebarWidgets(DevicePlatform.Windows, false, AppPreferences.Default, [first], update, [], null, null);
        var context = new StandaloneContext(DateTimeOffset.UnixEpoch);
        var initial = query.Answer(context);
        Assert.NotNull(initial.Cards[0].Update);
        Assert.Equal([SidebarWidgetAction.SkipUpdate, SidebarWidgetAction.DownloadUpdate], initial.Cards[0].Update!.Actions);
        var firstCard = initial.Cards[1];
        Assert.Equal(firstCard.Id, initial.SelectedId);
        Assert.Equal([SidebarWidgetAction.Pause], firstCard.Media!.Transport);

        var next = (query with {
            Media = [first with { Muted = true }, second],
            PreviousInsertions = initial.Insertions,
            SelectedId = initial.SelectedId
        }).Answer(context);
        Assert.Equal(next.Cards[2].Id, next.SelectedId);
        Assert.Equal(SidebarWidgetAction.Unmute, next.Cards[1].Media!.Mute);

        var settled = (query with {
            Media = [first, second],
            PreviousInsertions = next.Insertions,
            SelectedId = firstCard.Id
        }).Answer(context);
        Assert.Equal(firstCard.Id, settled.SelectedId);

        var toggled = (query with { Preferences = AppPreferences.Default with { HidesNowPlaying = true } }).Answer(context);
        Assert.NotNull(Assert.Single(toggled.Cards).Update);
        Assert.Empty((query with { IsPrivate = true }).Answer(context).Cards);
    }

    #endregion
}

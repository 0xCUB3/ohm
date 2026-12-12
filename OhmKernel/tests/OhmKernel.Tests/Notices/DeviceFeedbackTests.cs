using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Checks what the core decides for the default browser row, a link a
/// platform copies outside a command, and a native notice.
public sealed class DeviceFeedbackTests {
    #region Static Variables

    private static readonly StandaloneAnswers Answers = new();

    #endregion

    #region Actions - Default Browser

    /// Each reading offers the platform's own way to make Ohm the default
    /// where that would help: the Mac asks the system directly, iPhone, iPad
    /// and Windows open the system's settings, and nothing is offered while
    /// Ohm is the default, while the system cannot list it, or where it
    /// cannot be asked at all.
    [Fact]
    public void EachReadingOffersThePlatformsWayWhereItWouldHelp() {
        DefaultBrowserRequest? Offered(DevicePlatform platform, DefaultBrowserReading reading) =>
            Answers.Query(new DefaultBrowserPresentation(platform, reading)).Request;
        var helps = new[] {
            DefaultBrowserReading.Unchecked, DefaultBrowserReading.AnotherBrowser, DefaultBrowserReading.Indeterminate,
        };
        foreach (var reading in DefaultBrowserReading.All) {
            bool offers = helps.Contains(reading);
            Assert.Same(offers ? DefaultBrowserRequest.Direct : null, Offered(DevicePlatform.Desktop, reading));
            Assert.Same(offers ? DefaultBrowserRequest.SystemSettings : null, Offered(DevicePlatform.Mobile, reading));
            Assert.Same(offers ? DefaultBrowserRequest.SystemSettings : null, Offered(DevicePlatform.Windows, reading));
        }
    }

    #endregion

    #region Actions - Copied Links

    /// A link copied outside a command leaves through the same cleaning and
    /// Markdown as a command's copy.
    [Fact]
    public void ACopiedLinkOutsideACommandIsCleanedAsACommandsIs() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        const string url = "https://example.com/article?id=7&utm_source=news&fbclid=IwAR0#top";
        var link = app.Query(new PreparedCopiedLink(url, " Notes [draft] "));
        Assert.Equal("https://example.com/article?id=7#top", link.CleanedUrl);
        Assert.Equal(app.Query(new LinkToCopy(url)), link.CleanedUrl);
        Assert.Equal(@"[Notes \[draft\]](https://example.com/article?id=7#top)", link.Markdown);
        Assert.Equal("[example.com](https://example.com/article?id=7#top)", app.Query(new PreparedCopiedLink(url, null)).Markdown);
    }

    #endregion

    #region Actions - Notices

    /// A feature the shell numbers gets its own notice, and a number a newer
    /// shell sends before Ohm has words for it gets the general one.
    [Fact]
    public void AnUnknownShellFeatureGetsTheGeneralNotice() {
        ToastNotice Notice(int feature) => Answers.Query(new UnavailableFeatureNotice(feature)).Notice;
        Assert.Same(ToastNotice.UnavailableEyeDropper, Notice(5));
        Assert.Same(ToastNotice.UnavailableTranslation, Notice(9));
        Assert.Same(ToastNotice.Unavailable, Notice(10));
        Assert.Same(ToastNotice.Unavailable, Notice(-1));
        Assert.Same(ToastNotice.Unavailable, Notice(int.MaxValue));
    }

    #endregion
}

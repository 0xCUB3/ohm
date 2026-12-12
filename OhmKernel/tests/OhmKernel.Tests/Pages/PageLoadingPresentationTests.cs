using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed partial class BrowserContractsTests {
    [Fact]
    public void PresentPageLoadingWaitsOnlyForTheFirstPaintOfAVisibleDocument() {
        using var app = new OhmApp(new AppConfiguration(null, DevicePlatform.Windows));
        var opening = new PresentPageLoading(IsPresented: true, HasFailure: false, HasCommittedDocument: false,
            HasPainted: false, IsLoading: false, HasPendingNavigation: true);
        var waiting = new PageLoadingPresented(WaitsForPaint: true, RevealsDocument: false);
        var idle = new PageLoadingPresented(WaitsForPaint: false, RevealsDocument: false);

        Assert.Equal(waiting, app.Query(opening));
        Assert.Equal(waiting, app.Query(opening with { HasPainted = true }));
        Assert.Equal(waiting, app.Query(opening with { HasPendingNavigation = false, IsLoading = true }));
        Assert.Equal(waiting, app.Query(opening with { HasPendingNavigation = false, HasCommittedDocument = true }));
        Assert.Equal(idle, app.Query(opening with { HasPendingNavigation = false }));
        Assert.Equal(idle, app.Query(opening with { IsPresented = false }));
        Assert.Equal(idle, app.Query(opening with { HasFailure = true }));
        Assert.Equal(new PageLoadingPresented(WaitsForPaint: false, RevealsDocument: true),
            app.Query(opening with { HasCommittedDocument = true, HasPainted = true, IsLoading = true }));
    }
}

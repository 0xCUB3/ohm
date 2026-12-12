using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The Settings catalog: which destinations and per-Space tabs each platform
/// offers in order, engine-capability gating, and the shipped accessibility
/// identifier contract.
public sealed class SettingsCatalogTests {
    #region Actions - Platform Catalogs

    [Fact]
    public void MacCatalogWithEveryEngineCapabilityListsExpectedDestinationsAndSpaceTabsInOrder() {
        using var app = AppWithCapabilities(DevicePlatform.Desktop, EngineCapability.All);

        var catalog = app.Query(new SettingsCatalog());

        Assert.Equal([
            SettingsDestination.General,
            SettingsDestination.Tabs,
            SettingsDestination.Search,
            SettingsDestination.LookAndFeel,
            SettingsDestination.Links,
            SettingsDestination.Engines,
            SettingsDestination.Shortcuts,
            SettingsDestination.Sync,
            SettingsDestination.Privacy,
            SettingsDestination.AdBlocking,
            SettingsDestination.Passwords
        ], catalog.Leading);
        Assert.Equal([
            SettingsDestination.Agents,
            SettingsDestination.Advanced,
            SettingsDestination.About,
            SettingsDestination.Ask,
            SettingsDestination.Devices,
            SettingsDestination.Memory
        ], catalog.Trailing);
        Assert.Equal([
            SettingsDestination.General,
            SettingsDestination.Tabs,
            SettingsDestination.Search,
            SettingsDestination.LookAndFeel,
            SettingsDestination.Links,
            SettingsDestination.Engines,
            SettingsDestination.Shortcuts,
            SettingsDestination.Spaces,
            SettingsDestination.Sync,
            SettingsDestination.Privacy,
            SettingsDestination.AdBlocking,
            SettingsDestination.Passwords,
            SettingsDestination.Extensions,
            SettingsDestination.Agents,
            SettingsDestination.Advanced,
            SettingsDestination.FeatureFlags,
            SettingsDestination.About,
            SettingsDestination.MoreCustomization,
            SettingsDestination.Ask,
            SettingsDestination.Devices,
            SettingsDestination.Memory
        ], catalog.Offered);
        Assert.Equal([
            SettingsSpaceTab.Appearance,
            SettingsSpaceTab.Browsing,
            SettingsSpaceTab.Privacy,
            SettingsSpaceTab.Extensions
        ], catalog.SpaceTabs);
    }

    [Fact]
    public void MobileCatalogWithEveryEngineCapabilityListsExpectedDestinationsInOrder() {
        using var app = AppWithCapabilities(DevicePlatform.Mobile, EngineCapability.All);

        var catalog = app.Query(new SettingsCatalog());

        Assert.Equal([
            SettingsDestination.General,
            SettingsDestination.Tabs,
            SettingsDestination.Search,
            SettingsDestination.LookAndFeel,
            SettingsDestination.Links,
            SettingsDestination.Spaces,
            SettingsDestination.Sync,
            SettingsDestination.Privacy,
            SettingsDestination.AdBlocking,
            SettingsDestination.Passwords,
            SettingsDestination.Extensions,
            SettingsDestination.Advanced,
            SettingsDestination.About,
            SettingsDestination.Ask,
            SettingsDestination.Devices,
            SettingsDestination.Memory
        ], catalog.Leading);
        Assert.Empty(catalog.Trailing);
        Assert.Equal([
            .. catalog.Leading.SkipLast(3), SettingsDestination.MoreCustomization, SettingsDestination.Ask,
            SettingsDestination.Devices, SettingsDestination.Memory
        ], catalog.Offered);
        Assert.Empty(catalog.SpaceTabs);
    }

    [Fact]
    public void WindowsCatalogWithEveryEngineCapabilityListsExpectedDestinationsAndSpaceTabsInOrder() {
        using var app = AppWithCapabilities(DevicePlatform.Windows, EngineCapability.All);

        var catalog = app.Query(new SettingsCatalog());

        Assert.Equal([
            SettingsDestination.General,
            SettingsDestination.Tabs,
            SettingsDestination.Search,
            SettingsDestination.LookAndFeel,
            SettingsDestination.Links,
            SettingsDestination.Shortcuts,
            SettingsDestination.Privacy,
            SettingsDestination.AdBlocking
        ], catalog.Leading);
        Assert.Equal([
            SettingsDestination.Advanced,
            SettingsDestination.About
        ], catalog.Trailing);
        Assert.Equal([
            SettingsDestination.General,
            SettingsDestination.Tabs,
            SettingsDestination.Search,
            SettingsDestination.LookAndFeel,
            SettingsDestination.Links,
            SettingsDestination.Shortcuts,
            SettingsDestination.Spaces,
            SettingsDestination.Privacy,
            SettingsDestination.AdBlocking,
            SettingsDestination.Extensions,
            SettingsDestination.Advanced,
            SettingsDestination.FeatureFlags,
            SettingsDestination.About,
            SettingsDestination.MoreCustomization
        ], catalog.Offered);
        Assert.Equal([
            SettingsSpaceTab.Appearance,
            SettingsSpaceTab.Browsing,
            SettingsSpaceTab.Privacy,
            SettingsSpaceTab.Extensions
        ], catalog.SpaceTabs);
    }

    #endregion

    #region Actions - Engine Capabilities

    [Fact]
    public void CapabilityGatedDestinationsAndSpaceTabsFollowRegisteredEngines() {
        using var withoutCapabilities = AppWithCapabilities(DevicePlatform.Desktop, EngineCapability.Required);
        var limited = withoutCapabilities.Query(new SettingsCatalog());

        Assert.DoesNotContain(SettingsDestination.AdBlocking, limited.Leading);
        Assert.DoesNotContain(SettingsDestination.AdBlocking, limited.Offered);
        Assert.DoesNotContain(SettingsDestination.Extensions, limited.Offered);
        Assert.DoesNotContain(SettingsDestination.FeatureFlags, limited.Offered);
        Assert.DoesNotContain(SettingsSpaceTab.Extensions, limited.SpaceTabs);

        using var withCapabilities = AppWithCapabilities(DevicePlatform.Desktop, [
            .. EngineCapability.Required,
            EngineCapability.ContentBlocking,
            EngineCapability.Extensions,
            EngineCapability.FeatureFlags
        ]);
        var full = withCapabilities.Query(new SettingsCatalog());

        Assert.Contains(SettingsDestination.AdBlocking, full.Leading);
        Assert.Contains(SettingsDestination.AdBlocking, full.Offered);
        Assert.Contains(SettingsDestination.Extensions, full.Offered);
        Assert.Contains(SettingsDestination.FeatureFlags, full.Offered);
        Assert.Contains(SettingsSpaceTab.Extensions, full.SpaceTabs);
    }

    #endregion

    #region Actions - Accessibility Identifiers

    [Fact]
    public void EveryDestinationFollowsShippedAccessibilityIdentifierContract() {
        Assert.All(SettingsDestination.All, destination => {
            Assert.Equal($"settings-{destination.Name}", destination.AccessibilityIdentifier);
            Assert.Equal($"settings-form-{destination.Name}", destination.FormAccessibilityIdentifier);
        });
    }

    #endregion

    #region Actions - Fixtures

    private static OhmApp AppWithCapabilities(DevicePlatform platform, IReadOnlyList<EngineCapability> capabilities) {
        var app = new OhmApp(new AppConfiguration(null, platform));
        app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, capabilities, IsDefault: true), _ => { });
        return app;
    }

    #endregion
}

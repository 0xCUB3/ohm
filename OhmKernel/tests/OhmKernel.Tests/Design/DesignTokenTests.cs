using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Invariant checks over the core design token sets: valid value bounds, unique
/// names, and mutually exclusive spring vs. eased motion definitions.
public sealed class DesignTokenTests {
    #region Actions - Invariants

    [Fact]
    public void EveryDesignTokenFamilyHasUniqueNamesAndRoundTripsLookup() {
        AssertFamily(DesignRadius.All, member => member.Name, DesignRadius.Named);
        AssertFamily(DesignSpacing.All, member => member.Name, DesignSpacing.Named);
        AssertFamily(DesignOpacity.All, member => member.Name, DesignOpacity.Named);
        AssertFamily(DesignLayout.All, member => member.Name, DesignLayout.Named);
        AssertFamily(DesignBrandPalette.All, member => member.Name, DesignBrandPalette.Named);
        AssertFamily(DesignBrandTheme.All, member => member.Name, DesignBrandTheme.Named);
        AssertFamily(StatusTone.All, member => member.Name, StatusTone.Named);
        AssertFamily(DesignTypography.All, member => member.Name, DesignTypography.Named);
        AssertFamily(DesignMotionEase.All, member => member.Name, DesignMotionEase.Named);
        AssertFamily(DesignMotion.All, member => member.Name, DesignMotion.Named);
    }

    [Fact]
    public void MeasuresAndOpacitiesStayWithinValidBounds() {
        foreach (var radius in DesignRadius.All) {
            Assert.True(double.IsFinite(radius.Points) && radius.Points > 0, radius.Name);
        }
        foreach (var spacing in DesignSpacing.All) {
            Assert.True(double.IsFinite(spacing.Points) && spacing.Points > 0, spacing.Name);
        }
        foreach (var layout in DesignLayout.All) {
            Assert.True(double.IsFinite(layout.Points) && layout.Points > 0, layout.Name);
        }
        foreach (var opacity in DesignOpacity.All) {
            Assert.True(double.IsFinite(opacity.Alpha) && opacity.Alpha >= 0 && opacity.Alpha <= 1, opacity.Name);
        }
        foreach (var role in DesignTypography.All) {
            Assert.True(double.IsFinite(role.Size) && role.Size > 0, role.Name);
            Assert.InRange(role.Weight, 100, 900);
        }
    }

    [Fact]
    public void ColorChannelsStayWithinEightBitRange() {
        foreach (var swatch in DesignBrandPalette.All) {
            AssertRgb(swatch.Color, swatch.Name);
        }
        foreach (var role in DesignBrandTheme.All) {
            AssertRgb(role.Light, $"{role.Name}.Light");
            AssertRgb(role.Dark, $"{role.Name}.Dark");
        }
        foreach (var tone in StatusTone.All) {
            AssertRgb(tone.Light, $"{tone.Name}.Light");
            AssertRgb(tone.Dark, $"{tone.Name}.Dark");
        }
    }

    [Fact]
    public void MotionTokensAreEitherSpringOrEasedWithPositiveDuration() {
        Assert.True(DesignMotion.EntranceScale > 0 && DesignMotion.EntranceScale <= 1);
        Assert.True(DesignMotion.SidebarSlideStandardMilliseconds > 0);
        foreach (var motion in DesignMotion.All) {
            Assert.True(motion.DurationMilliseconds > 0, motion.Name);
            if (motion.DelayMilliseconds is { } delay) {
                Assert.True(delay >= 0, motion.Name);
            }
            bool isSpring = motion.Bounce is not null;
            bool isEased = motion.Ease is not null;
            Assert.NotEqual(isSpring, isEased);
            if (motion.Bounce is { } bounce) {
                Assert.True(double.IsFinite(bounce) && bounce >= 0 && bounce < 1, motion.Name);
            }
        }
    }

    private static void AssertFamily<T>(IReadOnlyList<T> all, Func<T, string> nameOf, Func<string?, T?> lookup)
        where T : class {
        Assert.NotEmpty(all);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var member in all) {
            string name = nameOf(member);
            Assert.False(string.IsNullOrWhiteSpace(name));
            Assert.True(seen.Add(name), $"Duplicate name {name} in {typeof(T).Name}.");
            Assert.Same(member, lookup(name));
        }
    }

    private static void AssertRgb(DesignRgb color, string label) {
        Assert.True(color.Red is >= 0 and <= 255, $"{label}.Red");
        Assert.True(color.Green is >= 0 and <= 255, $"{label}.Green");
        Assert.True(color.Blue is >= 0 and <= 255, $"{label}.Blue");
    }

    #endregion
}

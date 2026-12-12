using System.Globalization;
using System.Text.RegularExpressions;

using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests.Session;

/// Invariants for unit-box ohm and banner figures carried by the core's branding sets.
public sealed partial class OhmFigureTests {
    #region Static Variables

    [GeneratedRegex(@"([MLQCAHVZhv])([^MLQCAHVZhv]*)")]
    private static partial Regex PathCommandPattern();

    [GeneratedRegex(@"-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?")]
    private static partial Regex PathNumberPattern();

    #endregion

    #region Actions - Tests

    [Fact]
    public void EveryFixedBackplateHasAValidUnitPathInsideTheUnitBox() {
        foreach (var backplate in OhmBackplate.All) {
            if (!backplate.HasPlate || backplate.HasTeeth) {
                Assert.Null(backplate.UnitPath);
                continue;
            }
            Assert.False(string.IsNullOrWhiteSpace(backplate.UnitPath), $"{backplate.Name} must declare a UnitPath.");
            AssertUnitPathBounds(backplate.UnitPath!, minimum: 0, maximum: 1, backplate.Name);
        }
    }

    [Fact]
    public void EveryFixedFieldDivisionHasAValidUnitPathInsideTheUnitBox() {
        foreach (var division in OhmFieldDivision.All) {
            if (division == OhmFieldDivision.Plain || division.IsCounted) {
                Assert.Null(division.UnitPath);
                continue;
            }
            Assert.False(string.IsNullOrWhiteSpace(division.UnitPath), $"{division.Name} must declare a UnitPath.");
            AssertUnitPathBounds(division.UnitPath!, minimum: 0, maximum: 1, division.Name);
        }
    }

    [Fact]
    public void EveryOrdinaryUnitPathParsesWithinOvershootBounds() {
        foreach (var ordinary in OhmOrdinary.All) {
            if (ordinary.UnitPath is null) continue;
            AssertUnitPathBounds(ordinary.UnitPath, minimum: -0.15, maximum: 1.15, ordinary.Name);
        }
    }

    [Fact]
    public void EveryTrimRingHasPositiveScaleAndWeightMultiplier() {
        foreach (var trim in OhmTrim.All) {
            foreach (var ring in trim.Rings) {
                Assert.True(ring.Scale > 0, $"{trim.Name} ring scale must be positive.");
                Assert.True(ring.WeightMultiplier > 0, $"{trim.Name} ring weight multiplier must be positive.");
            }
        }
    }

    [Fact]
    public void EveryNonFlatFinishHasOrderedStopsInUnitRange() {
        foreach (var finish in OhmFinish.All) {
            if (finish == OhmFinish.Flat) {
                Assert.Empty(finish.Stops);
                continue;
            }
            Assert.True(finish.Stops.Count >= 2, $"{finish.Name} must declare at least two stops.");
            double previousOffset = -1;
            foreach (var stop in finish.Stops) {
                Assert.InRange(stop.Opacity, 0, 1);
                Assert.InRange(stop.Offset, 0, 1);
                Assert.True(stop.Offset > previousOffset, $"{finish.Name} stops must be strictly increasing.");
                previousOffset = stop.Offset;
            }
        }
    }

    [Fact]
    public void EveryNonFlatDepthShadowHasValidChannelsAndPositiveExtents() {
        foreach (var depth in OhmDepth.All) {
            if (depth == OhmDepth.None) {
                Assert.Null(depth.Shadow);
                continue;
            }
            var shadow = Assert.IsType<OhmShadow>(depth.Shadow);
            Assert.True(shadow.DropFraction > 0, $"{depth.Name} drop must be positive.");
            Assert.True(shadow.BlurFraction > 0, $"{depth.Name} blur must be positive.");
            Assert.InRange(shadow.Red, 0, 255);
            Assert.InRange(shadow.Green, 0, 255);
            Assert.InRange(shadow.Blue, 0, 255);
            Assert.InRange(shadow.Opacity, 0.001, 1);
        }
    }

    [Fact]
    public void EveryBannerPatternRegionsStayInUnitBoxAndNameValidColorSlots() {
        foreach (var pattern in SpaceBannerPattern.All) {
            Assert.NotEmpty(pattern.Rects);
            foreach (var rect in pattern.Rects) {
                Assert.InRange(rect.X, 0, 1);
                Assert.InRange(rect.Y, 0, 1);
                Assert.True(rect.Width > 0 && rect.X + rect.Width <= 1.0001, $"{pattern.Name} rect X/Width out of unit box.");
                Assert.True(rect.Height > 0 && rect.Y + rect.Height <= 1.0001, $"{pattern.Name} rect Y/Height out of unit box.");
                Assert.InRange(rect.ColorSlot, 0, SpaceBranding.MaximumColorCount - 1);
            }
            foreach (var polygon in pattern.Polygons) {
                Assert.True(polygon.Points.Count >= 3, $"{pattern.Name} polygon needs at least three vertices.");
                Assert.InRange(polygon.ColorSlot, 0, SpaceBranding.MaximumColorCount - 1);
                foreach (var point in polygon.Points) {
                    Assert.InRange(point.X, 0, 1);
                    Assert.InRange(point.Y, 0, 1);
                }
            }
        }
    }

    [Fact]
    public void EveryChargeLayoutAndWeightCarriesPositiveOrderedMeasures() {
        foreach (var layout in OhmChargeLayout.All) Assert.True(layout.BaseScale > 0, $"{layout.Name} base scale must be positive.");

        int previousFontWeight = 0;
        double previousStrokeWidth = 0;
        foreach (var weight in OhmChargeWeight.All) {
            Assert.True(weight.FontWeight > previousFontWeight, $"{weight.Name} font weight must increase.");
            Assert.True(weight.StrokeWidth > previousStrokeWidth, $"{weight.Name} stroke width must increase.");
            previousFontWeight = weight.FontWeight;
            previousStrokeWidth = weight.StrokeWidth;
        }
    }

    #endregion

    #region Actions - Path Verification

    /// Parses every SVG command in `path` and asserts every visited point stays within [`minimum`, `maximum`] on both axes.
    private static void AssertUnitPathBounds(string path, double minimum, double maximum, string label) {
        var matches = PathCommandPattern().Matches(path);
        Assert.NotEmpty(matches);
        double currentX = 0;
        double currentY = 0;
        foreach (Match match in matches) {
            char command = match.Groups[1].Value[0];
            double[] numbers = [.. PathNumberPattern().Matches(match.Groups[2].Value)
                .Select(number => double.Parse(number.Value, CultureInfo.InvariantCulture))];
            if (command == 'Z') {
                Assert.Empty(numbers);
                continue;
            }
            if (command == 'H') {
                Assert.NotEmpty(numbers);
                foreach (double x in numbers) {
                    currentX = x;
                    AssertPointInRange(currentX, currentY, minimum, maximum, label);
                }
                continue;
            }
            if (command == 'V') {
                Assert.NotEmpty(numbers);
                foreach (double y in numbers) {
                    currentY = y;
                    AssertPointInRange(currentX, currentY, minimum, maximum, label);
                }
                continue;
            }
            if (command == 'h') {
                Assert.NotEmpty(numbers);
                foreach (double dx in numbers) {
                    currentX += dx;
                    AssertPointInRange(currentX, currentY, minimum, maximum, label);
                }
                continue;
            }
            if (command == 'v') {
                Assert.NotEmpty(numbers);
                foreach (double dy in numbers) {
                    currentY += dy;
                    AssertPointInRange(currentX, currentY, minimum, maximum, label);
                }
                continue;
            }
            if (command == 'A') {
                Assert.True(numbers.Length > 0 && numbers.Length % 7 == 0, $"{label}: arc command needs groups of 7 numbers.");
                for (int index = 0; index < numbers.Length; index += 7) {
                    Assert.True(numbers[index] > 0 && numbers[index + 1] > 0, $"{label}: arc radii must be positive.");
                    currentX = numbers[index + 5];
                    currentY = numbers[index + 6];
                    AssertPointInRange(currentX, currentY, minimum, maximum, label);
                }
                continue;
            }
            Assert.True(numbers.Length > 0 && numbers.Length % 2 == 0, $"{label}: command {command} needs coordinate pairs.");
            for (int index = 0; index < numbers.Length; index += 2) {
                currentX = numbers[index];
                currentY = numbers[index + 1];
                AssertPointInRange(currentX, currentY, minimum, maximum, label);
            }
        }
    }

    private static void AssertPointInRange(double x, double y, double minimum, double maximum, string label) {
        const double tolerance = 1e-6;
        Assert.True(x >= minimum - tolerance && x <= maximum + tolerance, $"{label}: x={x} out of [{minimum}, {maximum}].");
        Assert.True(y >= minimum - tolerance && y <= maximum + tolerance, $"{label}: y={y} out of [{minimum}, {maximum}].");
    }

    #endregion
}

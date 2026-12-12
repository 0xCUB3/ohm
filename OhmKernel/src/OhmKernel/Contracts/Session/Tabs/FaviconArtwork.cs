namespace OhmKernel.Contracts;

/// A favicon's artwork as the platform decoded it, in straight-alpha RGBA bytes row by row,
/// and the colors it is seen in, as the Mac's `BrowserFaviconPaletteExtractor` finds them: the
/// pixels that show are binned, the bins clustered in OKLab, and of the clusters the background is
/// the one covering most of the icon and its edge, the primary color the most vivid one standing
/// apart from it, and the prominent colors those covering at least a tenth of the icon.
internal sealed class FaviconArtwork {
    #region Types

    /// A color of the artwork in OKLab, as the Mac's `BrowserFaviconColor.perceptualComponents`
    /// keeps it: its lightness and its two opponent axes.
    private readonly record struct ArtworkColor(double Lightness, double A, double B) {
        /// How far the color stands from gray.
        internal double Chroma => double.Hypot(A, B);

        /// The color in sRGB, each component held within 0 through 1.
        internal TabIconAccent Accent {
            get {
                double l = Cubed(Lightness + (0.3963377774 * A) + (0.2158037573 * B));
                double m = Cubed(Lightness - (0.1055613458 * A) - (0.0638541728 * B));
                double s = Cubed(Lightness - (0.0894841775 * A) - (1.2914855480 * B));
                return new(Encoded((4.0767416621 * l) - (3.3077115913 * m) + (0.2309699292 * s)),
                    Encoded((-1.2684380046 * l) + (2.6097574011 * m) - (0.3413193965 * s)),
                    Encoded((-0.0041960863 * l) - (0.7034186147 * m) + (1.7076147010 * s)));
            }
        }

        /// The color of `red`, `green` and `blue`, each held within 0 through 1.
        internal static ArtworkColor Of(double red, double green, double blue) {
            double linearRed = Linear(red);
            double linearGreen = Linear(green);
            double linearBlue = Linear(blue);
            double l = Math.Cbrt((0.4122214708 * linearRed) + (0.5363325363 * linearGreen) + (0.0514459929 * linearBlue));
            double m = Math.Cbrt((0.2119034982 * linearRed) + (0.6806995451 * linearGreen) + (0.1073969566 * linearBlue));
            double s = Math.Cbrt((0.0883024619 * linearRed) + (0.2817188376 * linearGreen) + (0.6299787005 * linearBlue));
            return new((0.2104542553 * l) + (0.7936177850 * m) - (0.0040720468 * s),
                (1.9779984951 * l) - (2.4285922050 * m) + (0.4505937099 * s), (0.0259040371 * l) + (0.7827717662 * m) - (0.8086757660 * s));
        }

        /// The squared distance between this color and `other`.
        internal double DistanceSquared(ArtworkColor other) {
            double lightness = Lightness - other.Lightness;
            double a = A - other.A;
            double b = B - other.B;
            return (lightness * lightness) + (a * a) + (b * b);
        }

        internal ArtworkColor Scaled(double factor) => new(Lightness * factor, A * factor, B * factor);

        internal ArtworkColor Plus(ArtworkColor other) => new(Lightness + other.Lightness, A + other.A, B + other.B);

        internal ArtworkColor Divided(double divisor) => new(Lightness / divisor, A / divisor, B / divisor);

        private static double Cubed(double root) => root * root * root;

        private static double Linear(double channel) {
            double held = Math.Min(Math.Max(channel, 0), 1);
            return held <= 0.04045 ? held / 12.92 : Math.Pow((held + 0.055) / 1.055, 2.4);
        }

        private static double Encoded(double channel) =>
            Math.Min(Math.Max(channel <= 0.0031308 ? 12.92 * channel : (1.055 * Math.Pow(channel, 1 / 2.4)) - 0.055, 0), 1);
    }

    /// One cluster of the artwork's colors: its color and how much of the icon, and of its edge, it
    /// covers, each pixel counted by its opacity.
    private readonly record struct Cluster(ArtworkColor Color, double Weight, double EdgeWeight);

    #endregion

    #region Static Variables

    /// The most clusters the colors gather into, and the most rounds that settle them.
    private const int ClusterLimit = 8;
    private const int IterationLimit = 8;

    /// The least opacity a pixel needs to count.
    private const double LeastOpacity = 0.05;

    /// The clusters stop moving once none moves farther than this, squared.
    private const double SettledMovement = 0.000_004;

    /// Two first centers closer than this, squared, are one.
    private const double DistinctCenters = 0.000_001;

    /// The share of the icon and the chroma a color needs to count as one of its hues.
    private const double LeastChromaticShare = 0.02;
    private const double LeastChroma = 0.04;

    /// The share of the icon a color must cover for the icon to be seen in it.
    private const double ProminentShare = 0.1;

    #endregion

    #region Variables

    private readonly byte[] rgbaPixels;
    private readonly int width;
    private readonly int height;

    #endregion

    #region Constructors

    internal FaviconArtwork(byte[] rgbaPixels, int width, int height) {
        ArgumentNullException.ThrowIfNull(rgbaPixels);
        this.rgbaPixels = rgbaPixels;
        this.width = width;
        this.height = height;
    }

    #endregion

    #region Actions - Palette

    /// The colors the icon is seen in, with the ring a pinned tab draws round it: the
    /// <paramref name="siteTheme"/> its page declares when that is distinctive, and otherwise the
    /// icon's primary color, as the Mac's `PinnedTabInteractionSurface` takes it. Artwork of the wrong
    /// size, or with nothing drawn, has no colors, and rings only in a distinctive site theme.
    internal FaviconPalette Palette(TabIconAccent? siteTheme) {
        var clusters = Clustered(Samples());
        if (clusters.Count == 0) return new(siteTheme?.Preferring(extracted: null), []);
        double totalWeight = clusters.Sum(cluster => cluster.Weight);
        var primary = clusters[PrimaryIndex(clusters, totalWeight)].Color.Accent;
        List<TabIconAccent> prominent = [.. clusters.Where(cluster => cluster.Weight / totalWeight >= ProminentShare)
            .OrderByDescending(cluster => cluster.Weight).Select(cluster => cluster.Color.Accent)];
        return new(siteTheme?.Preferring(primary) ?? primary, prominent.Count == 0 ? [primary] : prominent);
    }

    /// The index of the primary color: the one, among those covering enough of the icon, that is most
    /// vivid and stands farthest from the background, preferring the icon's hues to its grays, so a
    /// white or black logo on a brand color takes the brand color.
    private static int PrimaryIndex(IReadOnlyList<Cluster> clusters, double totalWeight) {
        double totalEdgeWeight = Math.Max(clusters.Sum(cluster => cluster.EdgeWeight), 1);
        int background = FirstLargest(Enumerable.Range(0, clusters.Count),
            index => (0.7 * (clusters[index].Weight / totalWeight)) + (0.3 * (clusters[index].EdgeWeight / totalEdgeWeight))) ?? 0;
        List<int> chromatic = [.. Enumerable.Range(0, clusters.Count)
            .Where(index => clusters[index].Weight / totalWeight >= LeastChromaticShare && clusters[index].Color.Chroma >= LeastChroma)];
        List<int> candidates = chromatic.Count > 0
            ? chromatic
            : [.. Enumerable.Range(0, clusters.Count)
                .Where(index => index != background && clusters[index].Weight / totalWeight >= LeastChromaticShare)];
        var ground = clusters[background].Color;
        return FirstLargest(candidates, index => Math.Sqrt(clusters[index].Weight / totalWeight) * (0.08 + clusters[index].Color.Chroma)
            * (0.2 + Math.Sqrt(clusters[index].Color.DistanceSquared(ground)))) ?? background;
    }

    #endregion

    #region Actions - Sampling

    /// The artwork's colors binned by their top five bits of each component, in the order of
    /// their bins, each the opacity-weighted mean of its pixels with how much of the icon, and of its
    /// edge, an eighth of its shorter side deep, it covers. Pixels nearly transparent are left out.
    /// Artwork whose bytes are not its size has none.
    private List<Cluster> Samples() {
        if (width <= 0 || height <= 0 || rgbaPixels.LongLength != (long)width * height * 4) return [];
        SortedDictionary<int, (double Red, double Green, double Blue, double Weight, double Edge)> bins = [];
        int edgeDepth = Math.Max(1, Math.Min(width, height) / 8);
        for (int y = 0; y < height; y++) {
            for (int x = 0; x < width; x++) {
                int offset = ((y * width) + x) * 4;
                double alpha = rgbaPixels[offset + 3] / 255.0;
                if (alpha < LeastOpacity) continue;
                int key = ((rgbaPixels[offset] >> 3) << 10) | ((rgbaPixels[offset + 1] >> 3) << 5) | (rgbaPixels[offset + 2] >> 3);
                bool isEdge = x < edgeDepth || x >= width - edgeDepth || y < edgeDepth || y >= height - edgeDepth;
                var bin = bins.GetValueOrDefault(key);
                bins[key] = (bin.Red + (rgbaPixels[offset] / 255.0 * alpha), bin.Green + (rgbaPixels[offset + 1] / 255.0 * alpha),
                    bin.Blue + (rgbaPixels[offset + 2] / 255.0 * alpha), bin.Weight + alpha, bin.Edge + (isEdge ? alpha : 0));
            }
        }
        return [.. bins.Values.Where(bin => bin.Weight > 0).Select(bin =>
            new Cluster(ArtworkColor.Of(bin.Red / bin.Weight, bin.Green / bin.Weight, bin.Blue / bin.Weight), bin.Weight, bin.Edge))];
    }

    #endregion

    #region Actions - Clustering

    /// The samples gathered into at most `ClusterLimit` clusters by weighted k-means in OKLab, each
    /// cluster at the weighted mean of its samples, leaving out any that gathers none.
    private static List<Cluster> Clustered(List<Cluster> samples) {
        if (samples.Count == 0) return [];
        var centers = FirstCenters(samples, Math.Min(ClusterLimit, samples.Count));
        for (int iteration = 0; iteration < IterationLimit; iteration++) {
            var sums = new ArtworkColor[centers.Count];
            var totals = new double[centers.Count];
            foreach (var sample in samples) {
                int nearest = Nearest(sample.Color, centers);
                sums[nearest] = sums[nearest].Plus(sample.Color.Scaled(sample.Weight));
                totals[nearest] += sample.Weight;
            }
            double movement = 0;
            List<ArtworkColor> next = [.. centers];
            for (int index = 0; index < centers.Count; index++) {
                if (totals[index] <= 0) continue;
                next[index] = sums[index].Divided(totals[index]);
                movement = Math.Max(movement, centers[index].DistanceSquared(next[index]));
            }
            centers = next;
            if (movement < SettledMovement) break;
        }
        var weights = new double[centers.Count];
        var edgeWeights = new double[centers.Count];
        foreach (var sample in samples) {
            int nearest = Nearest(sample.Color, centers);
            weights[nearest] += sample.Weight;
            edgeWeights[nearest] += sample.EdgeWeight;
        }
        return [.. Enumerable.Range(0, centers.Count).Where(index => weights[index] > 0)
            .Select(index => new Cluster(centers[index], weights[index], edgeWeights[index]))];
    }

    /// Up to `count` first centers: the sample covering most of the icon, its edge counted
    /// thrice, then each time the sample farthest from every center so far, weighted by the square
    /// root of how much it covers, until one lies on a center already. Each sample keeps its distance
    /// to the nearest center so far, so a new center is measured against each sample once.
    private static List<ArtworkColor> FirstCenters(List<Cluster> samples, int count) {
        int first = FirstLargest(Enumerable.Range(0, samples.Count), index => samples[index].Weight + (2 * samples[index].EdgeWeight)) ?? 0;
        List<ArtworkColor> centers = [samples[first].Color];
        double[] nearest = [.. samples.Select(sample => sample.Color.DistanceSquared(centers[0]))];
        double[] roots = [.. samples.Select(sample => Math.Sqrt(sample.Weight))];
        while (centers.Count < count) {
            int chosen = FirstLargest(Enumerable.Range(0, samples.Count), index => nearest[index] * roots[index]) ?? first;
            var candidate = samples[chosen].Color;
            if (!centers.All(center => center.DistanceSquared(candidate) > DistinctCenters)) break;
            centers.Add(candidate);
            for (int index = 0; index < samples.Count; index++)
                nearest[index] = Math.Min(nearest[index], samples[index].Color.DistanceSquared(candidate));
        }
        return centers;
    }

    /// The index of the center nearest `color`, the first of any that tie.
    private static int Nearest(ArtworkColor color, List<ArtworkColor> centers) {
        int nearest = 0;
        double least = color.DistanceSquared(centers[0]);
        for (int index = 1; index < centers.Count; index++) {
            double distance = color.DistanceSquared(centers[index]);
            if (!(distance < least)) continue;
            nearest = index;
            least = distance;
        }
        return nearest;
    }

    /// The first of `indices` whose `score` is largest, as Swift's `max(by:)` finds it, or null for none.
    private static int? FirstLargest(IEnumerable<int> indices, Func<int, double> score) {
        int? largest = null;
        double best = 0;
        foreach (int index in indices) {
            double value = score(index);
            if (largest is not null && !(best < value)) continue;
            largest = index;
            best = value;
        }
        return largest;
    }

    #endregion
}

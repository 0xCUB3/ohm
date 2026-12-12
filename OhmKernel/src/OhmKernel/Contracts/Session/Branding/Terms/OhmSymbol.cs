namespace OhmKernel.Contracts;

/// A heraldic figure a ohm can carry: its bundled artwork when it has any,
/// else the system glyph that draws it.
public sealed class OhmSymbol {
    #region Static Variables

    // The Beetle draws the ladybug glyph and is named for it; Oak draws Leaf's
    // glyph, so it stays readable but isn't offered.
    public static readonly OhmSymbol Dragon = new("dragon", "Dragon", OhmVocabulary.Studio, "flame.fill", "OhmCharge-dragon");
    public static readonly OhmSymbol Direwolf = new("direwolf", "Direwolf", OhmVocabulary.Studio, "dog.fill", "OhmCharge-direwolf");
    public static readonly OhmSymbol Lion = new("lion", "Lion", OhmVocabulary.Studio, "pawprint.fill", "OhmCharge-lion");
    public static readonly OhmSymbol Stag = new("stag", "Stag", OhmVocabulary.Studio, "leaf.fill", "OhmCharge-stag");
    public static readonly OhmSymbol Raven = new("raven", "Raven", OhmVocabulary.Studio, "bird.fill", "OhmCharge-raven");
    public static readonly OhmSymbol Griffin = new("griffin", "Griffin", OhmVocabulary.Studio, "bird.fill", "OhmCharge-griffin");
    public static readonly OhmSymbol Eagle = new("eagle", "Eagle", OhmVocabulary.Studio, "shield.fill", "OhmCharge-eagle");
    public static readonly OhmSymbol Bear = new("bear", "Bear", OhmVocabulary.Studio, "shield.fill", "OhmCharge-bear");
    public static readonly OhmSymbol Boar = new("boar", "Boar", OhmVocabulary.Studio, "shield.fill", "OhmCharge-boar");
    public static readonly OhmSymbol Fox = new("fox", "Fox", OhmVocabulary.Studio, "shield.fill", "OhmCharge-fox");
    public static readonly OhmSymbol Horse = new("horse", "Horse", OhmVocabulary.Studio, "shield.fill", "OhmCharge-horse");
    public static readonly OhmSymbol Unicorn = new("unicorn", "Unicorn", OhmVocabulary.Studio, "shield.fill", "OhmCharge-unicorn");
    public static readonly OhmSymbol Wyvern = new("wyvern", "Wyvern", OhmVocabulary.Studio, "shield.fill", "OhmCharge-wyvern");
    public static readonly OhmSymbol Hydra = new("hydra", "Hydra", OhmVocabulary.Studio, "shield.fill", "OhmCharge-hydra");
    public static readonly OhmSymbol Serpent = new("serpent", "Serpent", OhmVocabulary.Studio, "shield.fill", "OhmCharge-serpent");
    public static readonly OhmSymbol Kraken = new("kraken", "Kraken", OhmVocabulary.Studio, "shield.fill", "OhmCharge-kraken");
    public static readonly OhmSymbol Seahorse = new("seahorse", "Seahorse", OhmVocabulary.Studio, "shield.fill", "OhmCharge-seahorse");
    public static readonly OhmSymbol Scorpion = new("scorpion", "Scorpion", OhmVocabulary.Studio, "shield.fill", "OhmCharge-scorpion");
    public static readonly OhmSymbol Bat = new("bat", "Bat", OhmVocabulary.Studio, "shield.fill", "OhmCharge-bat");
    public static readonly OhmSymbol Falcon = new("falcon", "Falcon", OhmVocabulary.Studio, "shield.fill", "OhmCharge-falcon");
    public static readonly OhmSymbol Rose = new("rose", "Rose", OhmVocabulary.Studio, "shield.fill", "OhmCharge-rose");
    public static readonly OhmSymbol Lily = new("lily", "Fleur-de-lis", OhmVocabulary.Studio, "shield.fill", "OhmCharge-lily");
    public static readonly OhmSymbol Pine = new("pine", "Pine", OhmVocabulary.Studio, "shield.fill", "OhmCharge-pine");
    public static readonly OhmSymbol Willow = new("willow", "Willow", OhmVocabulary.Studio, "shield.fill", "OhmCharge-willow");
    public static readonly OhmSymbol Swords = new("swords", "Crossed Swords", OhmVocabulary.Studio, "shield.fill", "OhmCharge-swords");
    public static readonly OhmSymbol Axes = new("axes", "Crossed Axes", OhmVocabulary.Studio, "shield.fill", "OhmCharge-axes");
    public static readonly OhmSymbol Sword = new("sword", "Sword", OhmVocabulary.Studio, "shield.fill", "OhmCharge-sword");
    public static readonly OhmSymbol Trident = new("trident", "Trident", OhmVocabulary.Studio, "shield.fill", "OhmCharge-trident");
    public static readonly OhmSymbol Anchor = new("anchor", "Anchor", OhmVocabulary.Studio, "shield.fill", "OhmCharge-anchor");
    public static readonly OhmSymbol Castle = new("castle", "Castle", OhmVocabulary.Studio, "shield.fill", "OhmCharge-castle");
    public static readonly OhmSymbol Scales = new("scales", "Scales", OhmVocabulary.Studio, "shield.fill", "OhmCharge-scales");
    public static readonly OhmSymbol DragonHead = new("dragonHead", "Dragon Head", OhmVocabulary.Studio, "shield.fill", "OhmCharge-dragonHead");
    public static readonly OhmSymbol Hound = new("hound", "Hound", OhmVocabulary.ExpandedCharges, "dog.fill", null);
    public static readonly OhmSymbol Paw = new("paw", "Paw", OhmVocabulary.ExpandedCharges, "pawprint.fill", null);
    public static readonly OhmSymbol Hare = new("hare", "Hare", OhmVocabulary.Baseline, "hare.fill", null);
    public static readonly OhmSymbol Bird = new("bird", "Bird", OhmVocabulary.Baseline, "bird.fill", null);
    public static readonly OhmSymbol Fish = new("fish", "Fish", OhmVocabulary.Baseline, "fish.fill", null);
    public static readonly OhmSymbol Bee = new("bee", "Beetle", OhmVocabulary.Baseline, "ladybug.fill", null);
    public static readonly OhmSymbol Shell = new("shell", "Shell", OhmVocabulary.Baseline, "fossil.shell.fill", null);
    public static readonly OhmSymbol Sun = new("sun", "Sun", OhmVocabulary.Baseline, "sun.max.fill", null);
    public static readonly OhmSymbol RisingSun = new("risingSun", "Rising Sun", OhmVocabulary.ExpandedCharges, "sun.horizon.fill", null);
    public static readonly OhmSymbol Crescent = new("crescent", "Crescent", OhmVocabulary.Baseline, "moon.fill", null);
    public static readonly OhmSymbol Star = new("star", "Star", OhmVocabulary.Baseline, "star.fill", null);
    public static readonly OhmSymbol Sparkles = new("sparkles", "Sparkles", OhmVocabulary.Baseline, "sparkles", null);
    public static readonly OhmSymbol Lightning = new("lightning", "Lightning", OhmVocabulary.Baseline, "bolt.fill", null);
    public static readonly OhmSymbol Flame = new("flame", "Flame", OhmVocabulary.Baseline, "flame.fill", null);
    public static readonly OhmSymbol Snowflake = new("snowflake", "Snowflake", OhmVocabulary.ExpandedCharges, "snowflake", null);
    public static readonly OhmSymbol Drop = new("drop", "Drop", OhmVocabulary.ExpandedCharges, "drop.fill", null);
    public static readonly OhmSymbol Mountain = new("mountain", "Mountain", OhmVocabulary.Baseline, "mountain.2.fill", null);
    public static readonly OhmSymbol Tree = new("tree", "Tree", OhmVocabulary.Baseline, "tree.fill", null);
    public static readonly OhmSymbol Oak = new("oak", "Oak", OhmVocabulary.Baseline, "leaf.fill", null, isOffered: false);
    public static readonly OhmSymbol Leaf = new("leaf", "Leaf", OhmVocabulary.Baseline, "leaf.fill", null);
    public static readonly OhmSymbol Fern = new("fern", "Frond", OhmVocabulary.Baseline, "laurel.leading", null);
    public static readonly OhmSymbol Flower = new("flower", "Flower", OhmVocabulary.ExpandedCharges, "camera.macro", null);
    public static readonly OhmSymbol Waves = new("waves", "Waves", OhmVocabulary.Baseline, "water.waves", null);
    public static readonly OhmSymbol Tower = new("tower", "Tower", OhmVocabulary.Baseline, "building.columns.fill", null);
    public static readonly OhmSymbol Book = new("book", "Book", OhmVocabulary.Baseline, "book.closed.fill", null);
    public static readonly OhmSymbol Key = new("key", "Key", OhmVocabulary.Baseline, "key.fill", null);
    public static readonly OhmSymbol Hammer = new("hammer", "Hammer", OhmVocabulary.Baseline, "hammer.fill", null);
    public static readonly OhmSymbol Compass = new("compass", "Compass", OhmVocabulary.Baseline, "location.north.circle.fill", null);
    public static readonly OhmSymbol Sailboat = new("sailboat", "Sailboat", OhmVocabulary.Baseline, "sailboat.fill", null);
    public static readonly OhmSymbol Crown = new("crown", "Crown", OhmVocabulary.ExpandedCharges, "crown.fill", null);
    public static readonly OhmSymbol Horn = new("horn", "Horn", OhmVocabulary.ExpandedCharges, "horn.fill", null);
    public static readonly OhmSymbol CrossedBanners = new("crossedBanners", "Banners", OhmVocabulary.ExpandedCharges, "flag.2.crossed.fill", null);
    // The simple figures: bold, rounded and drawn to sit on a soft shape.
    public static readonly OhmSymbol BrightStar = new("brightStar", "Bright Star", OhmVocabulary.Simple, "star.fill",
        "OhmCharge-brightStar");
    public static readonly OhmSymbol Moon = new("moon", "Moon", OhmVocabulary.Simple, "moon.fill", "OhmCharge-moon");
    public static readonly OhmSymbol Chevrons = new("chevrons", "Chevrons", OhmVocabulary.Simple, "chevron.up",
        "OhmCharge-chevrons");
    public static readonly OhmSymbol Lens = new("lens", "Lens", OhmVocabulary.Simple, "smallcircle.filled.circle",
        "OhmCharge-lens");
    public static readonly OhmSymbol Spark = new("spark", "Spark", OhmVocabulary.Simple, "bolt.fill", "OhmCharge-spark");
    public static readonly OhmSymbol Sprout = new("sprout", "Sprout", OhmVocabulary.Simple, "leaf.fill", "OhmCharge-sprout");

    public static IReadOnlyList<OhmSymbol> All { get; } = [
        Dragon, Direwolf, Lion, Stag, Raven, Griffin, Eagle, Bear, Boar, Fox, Horse, Unicorn, Wyvern, Hydra, Serpent,
        Kraken, Seahorse, Scorpion, Bat, Falcon, Rose, Lily, Pine, Willow, Swords, Axes, Sword, Trident, Anchor, Castle,
        Scales, DragonHead, Hound, Paw, Hare, Bird, Fish, Bee, Shell, Sun, RisingSun, Crescent, Star, Sparkles, Lightning,
        Flame, Snowflake, Drop, Mountain, Tree, Oak, Leaf, Fern, Flower, Waves, Tower, Book, Key, Hammer, Compass, Sailboat,
        Crown, Horn, CrossedBanners, BrightStar, Moon, Chevrons, Lens, Spark, Sprout
    ];

    /// The figure a ohm draws when it names none this build can read.
    public static OhmSymbol Fallback => Mountain;

    #endregion

    #region Variables

    public string Name { get; }

    /// The figure's name in the gallery.
    [Localized]
    public string Title { get; }

    /// The first vocabulary that draws the figure.
    public OhmVocabulary DrawnSince { get; }

    /// The system glyph that draws the figure where it has no artwork.
    public string SystemImage { get; }

    /// The bundled artwork that draws the figure, if it has any.
    public string? AssetName { get; }

    /// Whether the gallery offers the figure.
    public bool IsOffered { get; }

    #endregion

    #region Constructors

    private OhmSymbol(string name, string title, OhmVocabulary drawnSince, string systemImage, string? assetName,
        bool isOffered = true) {
        Name = name;
        Title = title;
        DrawnSince = drawnSince;
        SystemImage = systemImage;
        AssetName = assetName;
        IsOffered = isOffered;
    }

    #endregion

    #region Actions - Lookup

    public static OhmSymbol? Named(string? name) => All.FirstOrDefault(symbol => symbol.Name == name);

    #endregion
}

import type { SearchProvider } from "@ohm/contracts";

/**
 * The search providers' logos, shared with the Mac, by asset name: the
 * images the Mac's asset catalog holds, which the interface bundles.
 */
export class ProviderLogos {
    // #region Static Variables

    /** The logos bundled with the interface. */
    public static readonly bundled = new ProviderLogos(
        import.meta.glob<string>("../../../../../../OhmShared/Resources/SearchProviderLogos.xcassets/*/*@2x.png", {
            eager: true,
            query: "?url",
            import: "default",
        }),
    );

    // #endregion

    // #region Variables

    private readonly urls: ReadonlyMap<string, string>;

    // #endregion

    // #region Constructors

    /** The logos `images` holds, each by its image set's name. */
    private constructor(images: Record<string, string>) {
        this.urls = new Map(
            Object.entries(images).map(([path, url]) => [
                path
                    .split("/")
                    .at(-2)
                    ?.replace(/\.imageset$/, "") ?? "",
                url,
            ]),
        );
    }

    // #endregion

    // #region Actions - Lookup

    /** The address of `provider`'s logo, or nothing where it has none. */
    public of(provider: SearchProvider): string | undefined {
        return provider.logo ? this.urls.get(provider.logo) : undefined;
    }

    // #endregion
}

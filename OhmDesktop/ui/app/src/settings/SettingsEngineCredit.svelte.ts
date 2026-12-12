import { EngineKind, SettingsLabel } from "@ohm/contracts";

// #region Types

/** The high-entropy version brands a host may expose. */
interface EngineNavigator extends Navigator {
    readonly userAgentData?: {
        getHighEntropyValues(hints: string[]): Promise<{ fullVersionList?: { brand: string; version: string }[] }>;
    };
}

// #endregion

/** The Settings sidebar's engine credit, with the full build when the host provides it. */
export class SettingsEngineCredit {
    // #region Static Variables

    /** The same engine may report its project's name or its branded build. */
    private static readonly engineBrands = [EngineKind.chromium.title, "Google Chrome"];

    /** The version reported by the engine in its user agent string. */
    private static readonly shortVersion = /Chrome\/([\d.]+)/;

    // #endregion

    // #region Variables

    /** The version read before the richer answer arrives or when it is unavailable. */
    private readonly short: string | null;

    /** The full build reported by the host. */
    private full = $state<string | null>(null);

    /** The credit shown beside the app version. */
    public get current(): string | null {
        const version = this.full ?? this.short;
        return version ? SettingsLabel.chromiumVersion.text.replace("%@", () => version) : null;
    }

    // #endregion

    // #region Constructors

    /** Reads the user agent and asks for the full build when the host supports it. */
    public constructor(browser: EngineNavigator) {
        this.short = SettingsEngineCredit.shortVersion.exec(browser.userAgent)?.[1] ?? null;
        $effect(() => void this.readFullVersion(browser));
    }

    // #endregion

    // #region Actions - Reading

    /** Takes the first reported version for this engine. */
    private async readFullVersion(browser: EngineNavigator): Promise<void> {
        const values = await browser.userAgentData?.getHighEntropyValues(["fullVersionList"]).catch(() => null);
        const engine = values?.fullVersionList?.find((entry) =>
            SettingsEngineCredit.engineBrands.includes(entry.brand),
        );
        if (engine) this.full = engine.version;
    }

    // #endregion
}

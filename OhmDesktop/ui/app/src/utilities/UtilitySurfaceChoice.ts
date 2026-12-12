import { UtilitySurface } from "@ohm/contracts";

/**
 * Persists which utility list the Common Lists button opens for each Space,
 * defaulting to Archive until the person chooses another list.
 */
export class UtilitySurfaceChoice {
    // #region Static Variables

    private static readonly storageKey = "ohm.utilities.surface";

    // #endregion

    // #region Actions - Persistence

    /** The list the Common Lists button opens in `spaceId`: the one chosen there, Archive at first. */
    public forSpace(spaceId: string): UtilitySurface {
        const stored = this.readStored();
        return UtilitySurface.named(stored[spaceId]) ?? UtilitySurface.archive;
    }

    /** Records `surface` as the Space's preferred list for future openings. */
    public choose(spaceId: string, surface: UtilitySurface): void {
        try {
            const stored = this.readStored();
            stored[spaceId] = surface.name;
            localStorage.setItem(UtilitySurfaceChoice.storageKey, JSON.stringify(stored));
        } catch {
            // The choice lasts this window only when storage is unavailable.
        }
    }

    private readStored(): Record<string, string> {
        try {
            const raw = localStorage.getItem(UtilitySurfaceChoice.storageKey);
            if (!raw) return {};
            const parsed: unknown = JSON.parse(raw);
            if (typeof parsed !== "object" || parsed === null) return {};
            return parsed as Record<string, string>;
        } catch {
            return {};
        }
    }

    // #endregion
}

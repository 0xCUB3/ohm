import { type DeviceAppearanceSeed, DeviceAppearanceStatics } from "@ohm/contracts";

import { LegacyAppearanceKey } from "./LegacyAppearanceKey";

/**
 * Reads the appearance values the desktop interface previously kept in
 * `localStorage` and builds the `DeviceAppearanceSeed` sent to the core's
 * `AdoptDeviceAppearance`, leaving the stored entries untouched.
 */
export class LegacyAppearance {
    // #region Variables

    private readonly storage: Storage;

    // #endregion

    // #region Constructors

    public constructor(storage: Storage) {
        this.storage = storage;
    }

    // #endregion

    // #region Actions - Adoption

    /** The appearance described by `localStorage`, or null when none of the old keys exist. */
    public read(): DeviceAppearanceSeed | null {
        let seed: DeviceAppearanceSeed = DeviceAppearanceStatics.default;
        let found = false;
        for (const entry of LegacyAppearanceKey.all) {
            const text = this.readItem(entry.key);
            if (text === null) continue;
            found = true;
            seed = entry.apply(text, seed);
        }
        return found ? seed : null;
    }

    private readItem(key: string): string | null {
        try {
            return this.storage.getItem(key);
        } catch {
            return null;
        }
    }

    // #endregion
}

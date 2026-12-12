import { SettingsLabel } from "@ohm/contracts";

import { WindowQuestion } from "../shell/questions/WindowQuestion";
import type { SearchProviderList } from "./SearchProviderList.svelte";

/**
 * The question Restore Defaults… asks before the built-in search providers
 * go back to how they ship, as the Mac's `BrowserSearchProvidersSettingsSection`
 * asks it; the providers the person added stay.
 */
export class RestoreSearchProvidersQuestion extends WindowQuestion {
    // #region Variables

    private readonly providers: SearchProviderList;

    // #endregion

    // #region Constructors

    public constructor(providers: SearchProviderList) {
        super({
            title: SettingsLabel.restoreProvidersQuestion.text,
            message: SettingsLabel.restoreProvidersMessage.text,
            confirmTitle: SettingsLabel.restoreDefaults.text,
            isDestructive: true,
        });
        this.providers = providers;
    }

    // #endregion

    // #region Actions - Answers

    public confirm(): void {
        this.providers.restoreDefaults();
    }

    // #endregion
}

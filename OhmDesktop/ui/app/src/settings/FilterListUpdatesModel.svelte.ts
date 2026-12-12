import { type FilterLists, RefreshFilterLists, SettingsLabel } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { FilterListUpdater } from "../FilterListUpdater";
import type { Session } from "../Session";

// #region Types

interface RelativeTimeUnit {
    readonly unit: Intl.RelativeTimeFormatUnit;
    readonly seconds: number;
}

// #endregion

/**
 * When the active filter lists were last updated and the Update Now action,
 * as the Mac's BrowserFilterListsSettingsSection shows them
 * (`SettingsSurface.filterListUpdates`).
 */
export class FilterListUpdatesModel {
    // #region Static Variables

    private static readonly minuteIntervalMs = 60_000;
    private static readonly relativeUnits: readonly RelativeTimeUnit[] = [
        { unit: "year", seconds: 31_536_000 },
        { unit: "month", seconds: 2_592_000 },
        { unit: "week", seconds: 604_800 },
        { unit: "day", seconds: 86_400 },
        { unit: "hour", seconds: 3_600 },
        { unit: "minute", seconds: 60 },
    ];

    // #endregion

    // #region Variables

    private readonly session: Session;
    private minutes = $state(0);

    /** Whether a manual filter list refresh is currently running. */
    public isUpdating = $state(false);

    /** Button title for checking filter list updates now. */
    public readonly updateNowTitle = SettingsLabel.filterListUpdateNow.text;

    /** Relative timestamp of the latest active list update, or status while updating or before first download. */
    public get updatedText(): string {
        void this.minutes;
        if (this.isUpdating) return SettingsLabel.filterListUpdating.text;
        const latest = this.lastUpdate;
        return latest ? this.formatRelative(latest) : SettingsLabel.filterListNotYetUpdated.text;
    }

    private get filterLists(): FilterLists | null {
        return this.session.state.filterLists;
    }

    private get lastUpdate(): Date | null {
        const current = this.filterLists;
        if (!current) return null;
        const dates = [
            ...current.lists.filter((state) => state.isOn).map((state) => state.updatedAt),
            ...current.customLists.filter((state) => state.list.isOn).map((state) => state.updatedAt),
        ].filter((date): date is Date => date !== null);
        return dates.length > 0 ? new Date(Math.max(...dates.map((date) => date.getTime()))) : null;
    }

    // #endregion

    // #region Constructors

    /** Creates the filter list updates model for `session` and keeps its relative timestamp ticking while mounted. */
    public constructor(session: Session) {
        this.session = session;
        $effect(() => {
            const timer = setInterval(() => {
                this.minutes += 1;
            }, FilterListUpdatesModel.minuteIntervalMs);
            return () => clearInterval(timer);
        });
    }

    // #endregion

    // #region Actions - Updating

    /** Asks the core to refresh filter lists and runs the platform updater. */
    public async updateNow(): Promise<void> {
        try {
            await this.session.core.send(RefreshFilterLists());
        } catch (error: unknown) {
            if (error instanceof CoreRejection) return;
            throw error;
        }
        this.isUpdating = true;
        try {
            await FilterListUpdater.current?.check();
        } finally {
            this.isUpdating = false;
        }
    }

    private formatRelative(date: Date): string {
        const seconds = (date.getTime() - Date.now()) / 1000;
        const format = new Intl.RelativeTimeFormat(navigator.language, { numeric: "auto" });
        for (const entry of FilterListUpdatesModel.relativeUnits) {
            if (Math.abs(seconds) >= entry.seconds) {
                return format.format(Math.round(seconds / entry.seconds), entry.unit);
            }
        }
        return format.format(Math.round(seconds), "second");
    }

    // #endregion
}

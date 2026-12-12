import { type AdjacentDirection, ShowAdjacentSpace, ShowSpace } from "@ohm/contracts";

import type { Session } from "../Session";
import type { PageStills } from "./PageStills";
import type { SpacePager, SpacePagerNavigation } from "./SpacePager";

/** Hands off a Space selection between the desktop pager and the core. */
export class SpaceNavigation implements SpacePagerNavigation {
    // #region Variables

    private readonly window: Session;
    private readonly pager: SpacePager;
    private readonly stills: PageStills;

    // #endregion

    // #region Constructors

    /** Keeps this window's stills and pager together while a selection commits. */
    public constructor(window: Session, pager: SpacePager, stills: PageStills) {
        this.window = window;
        this.pager = pager;
        this.stills = stills;
    }

    // #endregion

    // #region Actions - Selection

    /** Shows a clicked Space when the strip arrives, or asks at once when it cannot slide. */
    public show(spaceId: string): Promise<unknown> {
        if (this.pager.lead(spaceId, true)) return Promise.resolve();
        const { core, windowId } = this.window;
        this.stills.leaving(core);
        return core.send(ShowSpace({ windowId, spaceId }));
    }

    /** Commits a swipe or a click that has reached its destination. */
    public arrived(spaceId: string): void {
        const { core, windowId } = this.window;
        this.stills.leaving(core);
        void core.send(ShowSpace({ windowId, spaceId })).catch(() => this.pager.abandon(spaceId));
    }

    /** Advances from the pending or shown Space in the given direction. */
    public step(direction: AdjacentDirection): void {
        void this.showAdjacent(direction).catch(() => undefined);
    }

    private showAdjacent(direction: AdjacentDirection): Promise<unknown> {
        const { core, windowId } = this.window;
        const target = this.pager.noteStep(direction);
        this.stills.leaving(core);
        const led = target !== null && this.pager.lead(target);
        const intent = ShowAdjacentSpace({ windowId, direction });
        return this.afterSlideStarts(led, () => core.send(intent)).catch((error: unknown) => {
            if (target) this.pager.abandon(target);
            throw error;
        });
    }

    private afterSlideStarts<T>(led: boolean, ask: () => Promise<T>): Promise<T> {
        if (!led) return ask();
        // Give the compositor's first frame priority over the core's update.
        return new Promise<T>((resolve, reject) => {
            let asked = false;
            const once = (): void => {
                if (asked) return;
                asked = true;
                ask().then(resolve, reject);
            };
            requestAnimationFrame(once);
            setTimeout(once, 50);
        });
    }

    // #endregion
}

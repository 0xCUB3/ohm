import type { Component } from "svelte";

import {
    type SetupPlace,
    type SetupPlaceVisitor,
    type SetupSourcePlace,
    type SetupSpacePlace,
    type SetupStepPlace,
    SetupWalkStep,
    type SetupWalkStepVisitor,
    type SetupWelcomePlace,
    visitSetupPlace,
    visitSetupWalkStep,
} from "@ohm/contracts";
import { brand } from "@ohm/design";

import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import BringPage from "./pages/BringPage.svelte";
import HomePage from "./pages/HomePage.svelte";
import ImportReviewPage from "./pages/ImportReviewPage.svelte";
import SpacePage from "./pages/SpacePage.svelte";
import SpacesPage from "./pages/SpacesPage.svelte";
import type { SetupWindowModel } from "./SetupWindowModel.svelte";

// #region Types

/** The page on the sheet, ready below the welcome when the welcome covers it. */
export interface SetupPage {
    /** The same key keeps the opening page in place as the welcome fades. */
    readonly key: string;
    /** The view that draws the page. */
    readonly component: Component<Record<string, unknown>>;
    /** The inputs checked against the view's props when the page was paired. */
    readonly props: Record<string, unknown>;
    /** Whether the welcome covers the page. */
    readonly landing: boolean;
}

/** The presentation shared by a step's page and chip. */
interface SetupPageStep {
    readonly page: SetupPage;
    readonly paper: readonly number[];
}

// #endregion

/** Draws the core's Setup places and step chips, as the Mac's BrowserSetupStepsPanel draws its destinations. */
export class SetupPages implements SetupPlaceVisitor<SetupPage>, SetupWalkStepVisitor<SetupPageStep> {
    // #region Static Variables

    /** BrowserSetupStepChips' tilt, as if each chip was laid down by hand. */
    public static readonly tilts = [-2, 1.5, -1, 2];

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly walk: SetupWindowModel;
    private readonly menus: CoreMenuPresenter;

    // #endregion

    // #region Constructors

    /** Pairs each Setup place with the page that draws it and the window objects it uses. */
    public constructor(session: Session, walk: SetupWindowModel, menus: CoreMenuPresenter) {
        this.session = session;
        this.walk = walk;
        this.menus = menus;
    }

    // #endregion

    // #region Actions - Places

    /** The page under the welcome or on the steps panel for this place. */
    public of(place: SetupPlace): SetupPage {
        return visitSetupPlace(place, this);
    }

    /** Keeps the opening step's page ready beneath the welcome. */
    public setupWelcomePlace(_place: SetupWelcomePlace): SetupPage {
        const opening = this.walk.flow?.walk.opening;
        if (!opening) throw new Error("SetupWelcomePlace arrived without its opening step.");
        return { ...visitSetupWalkStep(opening, this).page, landing: true };
    }

    /** Draws the step's main page. */
    public setupStepPlace(place: SetupStepPlace): SetupPage {
        return visitSetupWalkStep(place.step, this).page;
    }

    /** Draws the draft Space's own page. */
    public setupSpacePlace(place: SetupSpacePlace): SetupPage {
        return this.page(`space-${place.spaceId}`, SpacePage, {
            session: this.session,
            spaceId: place.spaceId,
            title: null,
        });
    }

    /** Draws the Spaces of the reviewed browser. */
    public setupSourcePlace(place: SetupSourcePlace): SetupPage {
        return this.page(place.source.name, ImportReviewPage, { model: this.walk.importing });
    }

    // #endregion

    // #region Actions - Steps

    /** Pairs the installed browsers page with its chip's paper. */
    public bring(): SetupPageStep {
        return {
            page: this.page(SetupWalkStep.bring.name, BringPage, { model: this.walk.importing }),
            paper: brand.sky,
        };
    }

    /** Pairs the first draft Space's page with its chip's paper. */
    public yourSpace(): SetupPageStep {
        const step = SetupWalkStep.yourSpace;
        return {
            page: this.page(step.name, SpacePage, {
                session: this.session,
                spaceId: this.walk.flow?.walk.editedSpaceId ?? this.walk.firstSpaceId,
                title: step.title,
            }),
            paper: brand.coral,
        };
    }

    /** Pairs the draft Spaces list with its chip's paper. */
    public spaces(): SetupPageStep {
        return {
            page: this.page(SetupWalkStep.spaces.name, SpacesPage, {
                session: this.session,
                menus: this.menus,
                walk: this.walk,
            }),
            paper: [141, 191, 154],
        };
    }

    /** Pairs the final choices with their chip's paper. */
    public home(): SetupPageStep {
        return { page: this.page(SetupWalkStep.home.name, HomePage, { session: this.session }), paper: brand.butter };
    }

    /** The color of the paper a step's chip is drawn on. */
    public paper(step: SetupWalkStep): string {
        return visitSetupWalkStep(step, this).paper.join(" ");
    }

    private page<Props extends Record<string, unknown>>(
        key: string,
        component: Component<Props>,
        props: Props,
    ): SetupPage {
        return { key, component: component as unknown as SetupPage["component"], props, landing: false };
    }

    // #endregion
}

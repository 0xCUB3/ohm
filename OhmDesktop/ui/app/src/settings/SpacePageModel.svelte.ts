import type { Attachment } from "svelte/attachments";

import {
    MenuLabel,
    PromptLabel,
    SetSpaceIdentity,
    SettingsLabel,
    SettingsSpaceTab,
    SetupLabel,
    SpaceGroupOhmMenu,
    SpaceMenuAction,
    SpaceMenuChoice,
    SpacePageMenu,
    type SpaceState,
} from "@ohm/contracts";

import { KeyboardKey } from "../core/KeyboardKey";
import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";
import type { Choice } from "./controls";
import { SettingsScrollPosition } from "./controls/SettingsScrollPosition";
import { SettingsPageModel } from "./SettingsPageModel.svelte";
import type { SettingsViewModel } from "./SettingsViewModel.svelte";
import { WindowSettings } from "./WindowSettings";

// #region Types

/** The Settings tab and the Space whose page it draws. */
export interface SpacePageSource {
    readonly settings: SettingsViewModel;
    readonly space: SpaceState;
}

// #endregion

/** BrowserSettingsSpacePage: the Space's identity, group, access grant and current Settings tab. */
export class SpacePageModel {
    // #region Variables

    /** The Settings tab and the Space it shows. */
    private readonly source: SpacePageSource;

    /** The name being edited and the Space it belongs to. */
    private name = $state.raw<{ spaceId: string; draft: string } | null>(null);

    /** The core's titles for the Space page. */
    public readonly labels = SettingsLabel;

    /** Cancels the active verification from the locked Settings page. */
    public readonly cancelText = PromptLabel.cancel.text;

    /** The text of the action that adds a member to the group. */
    public readonly newSubSpace = MenuLabel.newSubSpace.text;

    /** What the name field shows where the Space has no name. */
    public readonly untitled = SetupLabel.untitledSpace.text;

    /** The window sharing the Space's core. */
    public get session(): Session {
        return this.source.settings.source.session;
    }

    /** The Space whose Settings show. */
    public get space(): SpaceState {
        return this.source.space;
    }

    /** The tab chosen in this Settings tab. */
    public get tab(): SettingsSpaceTab {
        return this.source.settings.navigation.spaceTab;
    }

    /** The Space's name, including the current edit. */
    public readonly draft = $derived.by(() => {
        const editing = this.name;
        return editing?.spaceId === this.space.id ? editing.draft : this.space.settings.name;
    });

    /** The Space's identity, followed separately from changes to its settings. */
    private readonly spaceId = $derived(this.space.id);

    /** Moves focus to the name when the window requests a rename. */
    public readonly renameField: Attachment<HTMLInputElement> | undefined = $derived(
        WindowSettings.of(this.session)?.rename.field(this.spaceId),
    );

    /** Whether the window is private and doesn't offer Space groups. */
    public readonly isPrivate = $derived.by(
        () => (
            this.session.coreVersion,
            this.session.core.state.workspaces.get(this.session.workspaceId)?.kind.isPrivate ?? false
        ),
    );

    /** Whether the Space is locked, hiding its settings until it is unlocked. */
    public readonly locked = $derived.by(
        () => (this.session.coreVersion, SpaceAccess.shared.isLocked(this.session.core, this.space)),
    );

    /** Whether anyone's unlock attempt has the device's attention. */
    public readonly anyAuthenticating = $derived.by(
        () => (
            this.session.coreVersion,
            SpaceAccess.shared.useIsVerifying(this.session) || SpaceAccess.shared.isAuthenticating(this.session.core)
        ),
    );

    /** Whether this Space's unlock attempt is awaiting the owner's response. */
    public readonly authenticating = $derived(SpaceAccess.shared.useIsVerifying(this.session, this.space.id));

    /** The accessible name of the unlock action. */
    public readonly unlockLabel = $derived(
        this.authenticating
            ? SettingsLabel.authenticating.text
            : SettingsLabel.unlockSpaceNamed.text.replace("%@", () => this.space.settings.name),
    );

    /** The message under the lock section after a failed unlock, or the usual directions. */
    public readonly lockedFooter = $derived.by(() => {
        return (
            SpaceAccess.shared.useAccessFailure(this.session, this.space.id) ?? SettingsLabel.unlockSpaceSettings.text
        );
    });

    /** The group of Spaces whose ohms are shown together. */
    public readonly members = $derived.by(() => {
        const primaryId = this.space.membership?.primaryId ?? this.space.id;
        return this.source.settings.source.spaces.filter(
            (candidate) => candidate.id === primaryId || candidate.membership?.primaryId === primaryId,
        );
    });

    /** The member after which the group can add another Space. */
    private readonly last = $derived(this.members.at(-1) ?? this.space);

    /** Whether the group can add another Space immediately. */
    public readonly offersAnother = $derived.by(
        () => (
            this.session.coreVersion,
            !this.isPrivate &&
                !(
                    this.session.core.state.workspaces
                        .get(this.session.workspaceId)
                        ?.spaceDeletions.some((entry) => entry.spaceId === this.last.id) ?? false
                )
        ),
    );

    /** The prepared navigation answer for the selected tab. */
    public get navigation(): SettingsViewModel["navigation"] {
        return this.source.settings.navigation;
    }

    /** The menu layer the Space page opens on. */
    public get menus(): SettingsViewModel["source"]["menus"] {
        return this.source.settings.source.menus;
    }

    /** The tabs offered for this Space, in core order. */
    public readonly tabs: readonly Choice<SettingsSpaceTab>[] = $derived.by(() =>
        this.source.settings.tabs.map((tab) => ({ value: tab, label: tab.title })),
    );

    /** Identifies the currently drawn scrolling page. */
    public readonly scrollKey = $derived(`${this.space.id}:${this.tab.name}`);

    /** Associates the current scrolling page with its remembered position. */
    public readonly scroll: ReturnType<typeof SettingsScrollPosition.binding> = $derived.by(() =>
        SettingsScrollPosition.binding(this.source.settings.scrolls, this.scrollKey),
    );

    /** Appearance is drawn by the ohm studio and takes the wide column. */
    public readonly showsAppearance = $derived(this.tab === SettingsSpaceTab.appearance);

    /** The column class for the selected tab. */
    public readonly column = $derived(this.showsAppearance ? "settings-column wide" : "settings-column");

    /** The core question for the selected tab when it has a described page. */
    public readonly question = $derived(SettingsPageModel.spaceTabQuestion(this.session, this.tab, this.space.id));

    // #endregion

    // #region Constructors

    /** Opens the selected Space's page over the parent Settings tab. */
    public constructor(source: SpacePageSource) {
        this.source = source;
    }

    // #endregion

    // #region Actions - Editing

    /** Keeps a draft for the Space whose name is being typed. */
    public typeName(event: Event & { currentTarget: HTMLInputElement }): void {
        this.name = { spaceId: this.space.id, draft: event.currentTarget.value };
    }

    /** Commits the edited name when focus leaves the field. */
    public commitName(): void {
        const space = this.space;
        if (!this.name || this.name.spaceId !== space.id) return;
        const next = this.name.draft.trim();
        this.name = null;
        if (next === space.settings.name) return;
        void this.session.core
            .send(
                SetSpaceIdentity({
                    workspaceId: this.session.workspaceId,
                    spaceId: space.id,
                    name: next,
                    symbol: space.settings.symbol,
                    accent: space.settings.accent,
                }),
            )
            .catch(() => {});
    }

    /** Commits on Return and drops the draft on Escape. */
    public nameKey(event: KeyboardEvent & { currentTarget: HTMLInputElement }): void {
        if (KeyboardKey.enter.matches(event)) event.currentTarget.blur();
        if (KeyboardKey.escape.matches(event)) this.name = null;
    }

    // #endregion

    // #region Actions - Navigation and menus

    /** Shows another Space's page in this Settings tab. */
    public openSpace(spaceId: string): void {
        this.source.settings.showSpace(spaceId);
    }

    /** Selects a tab when the core's answer for what it draws is in. */
    public selectTab(tab: SettingsSpaceTab): void {
        this.navigation.showSpaceTab(tab);
    }

    /** Prompts to unlock the Space showing on this page. */
    public unlock(): void {
        void SpaceAccess.shared.unlockSpace(this.session, this.space);
    }

    /** Cancels the locked Settings page’s verification. */
    public cancelVerification(): void {
        SpaceAccess.shared.cancelVerification(this.session);
    }

    /** Shows the core's actions for the Space's page. */
    public openPageMenu(event: MouseEvent & { currentTarget: HTMLButtonElement }): void {
        this.menus.openBelow(
            event.currentTarget,
            SpacePageMenu({
                workspaceId: this.session.workspaceId,
                windowId: this.session.windowId,
                spaceId: this.space.id,
            }),
            4,
        );
    }

    /** Shows the core's actions for a ohm in the Space's group. */
    public openGroupMenu(event: MouseEvent, spaceId: string): void {
        this.menus.openAt(
            event,
            SpaceGroupOhmMenu({ workspaceId: this.session.workspaceId, windowId: this.session.windowId, spaceId }),
        );
    }

    /** Adds a Sub-Space at the end of the group. */
    public addSubSpace(): void {
        this.menus.choose(
            SpaceMenuChoice({
                workspaceId: this.session.workspaceId,
                spaceId: this.last.id,
                action: SpaceMenuAction.newSubSpace,
            }),
        );
    }

    // #endregion
}

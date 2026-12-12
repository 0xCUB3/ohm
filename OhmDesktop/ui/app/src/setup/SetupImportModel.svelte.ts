import {
    BeginImportCommit,
    ContinueImport,
    FailImport,
    FinishImportCommit,
    type ImportLeftOut,
    ImportReviewedSpaces,
    type ImportSource,
    type InstalledImportProfile,
    InstalledImportProfiles,
    InstalledImportSources,
    messageOfRejection,
    OfferImportSources,
    ReadInstalledImport,
    ReviewImport,
    SetupFailureReason,
    type SetupFlowState,
    SetupLabel,
    SetupPhase,
    type SetupReviewSpace,
    SetupSourcePlace,
    ShowImportSpace,
    ShowSetupPlace,
    TextFormat,
    ToggleImportSource,
} from "@ohm/contracts";

import type { Session } from "../Session";
import { SetupRefusal } from "./SetupRefusal";

/** The installed-source and profile steps of the Mac's BrowserOnboardingFlow. */
export class SetupImportModel {
    // #region Variables

    private readonly session: Session;
    private readonly flow = $derived.by<SetupFlowState | null>(() => {
        this.session.coreVersion;
        return this.session.core.state.setupFlow;
    });

    private profileSource = $state.raw<ImportSource | null>(null);
    private chosenProfile = $state<InstalledImportProfile | null>(null);
    public profiles = $state.raw<readonly InstalledImportProfile[]>([]);
    public searching = $state(false);
    public looked = $state(false);
    public working = $state(false);
    public error = $state<string | null>(null);

    public readonly sources = $derived(this.looked ? (this.flow?.offered ?? []) : []);
    public readonly noBrowsers = $derived(this.looked && this.sources.length === 0);
    public readonly review = $derived(this.flow?.review ?? null);
    public readonly spaces = $derived(this.review?.spaces.filter((space) => space.included) ?? []);
    public readonly incoming = $derived(this.spaces.filter((space) => space.destinationId === null));
    public readonly reading = $derived(this.flow?.phase === SetupPhase.reading);
    public readonly applying = $derived(this.flow?.phase === SetupPhase.committing);
    public readonly failure = $derived(this.flow?.failure?.detail ?? this.error);
    public readonly canRetry = $derived(this.failure !== null && this.profileSource !== null);
    public readonly showProfiles = $derived(this.profiles.length > 0 && !this.review?.hasIncludedSpaces);
    public readonly shownSpace = $derived(this.spaces.find((space) => this.review?.shownSpaceId === space.source.id));
    public readonly previewSpaceId = $derived(this.shownSpace?.destinationId ?? this.shownSpace?.source.id ?? null);
    public readonly shownTabs = $derived.by(() => {
        const space = this.shownSpace;
        if (!space) return [];
        const included = new Set(space.includedTabIds);
        return space.source.tabs.filter((tab) => included.has(tab.id));
    });

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Choosing

    /** Checks only which known data folders exist on this device. */
    public async look(): Promise<void> {
        if (this.searching || this.working) return;
        this.searching = true;
        this.error = null;
        const { core } = this.session;
        try {
            const installed = await core.query(InstalledImportSources());
            await core.send(OfferImportSources({ installed }));
            this.looked = true;
        } catch (failure) {
            this.error = SetupRefusal.of(failure).message;
        } finally {
            this.searching = false;
        }
    }

    /** Opens a ready review or looks up the source's profile names. */
    public async choose(source: ImportSource): Promise<void> {
        if (this.working || this.searching) return;
        if (this.isReady(source)) {
            try {
                await this.openReview(source);
            } catch (failure) {
                this.error = SetupRefusal.of(failure).message;
            }
            return;
        }
        this.working = true;
        this.profileSource = source;
        this.chosenProfile = null;
        this.profiles = [];
        this.error = null;
        const { core } = this.session;
        try {
            for (const chosen of this.flow?.selected ?? []) {
                await core.send(ToggleImportSource({ source: chosen }));
            }
            await core.send(ToggleImportSource({ source }));
            this.profiles = await core.query(InstalledImportProfiles({ source }));
            if (this.profiles.length === 0) {
                const detail = TextFormat.shared.format(SetupLabel.importNoProfiles.text, [source.title]);
                await core.send(FailImport({ source, reason: SetupFailureReason.dataFolder, detail }));
            }
        } catch (failure) {
            this.error = SetupRefusal.of(failure).message;
        } finally {
            this.working = false;
        }
    }

    /** Clears the selection and the review when the person leaves this browser out. */
    public async leaveOut(source: ImportSource): Promise<void> {
        if (this.working || this.searching || !this.isChosen(source)) return;
        this.working = true;
        try {
            await this.session.core.send(ToggleImportSource({ source }));
            this.profileSource = null;
            this.chosenProfile = null;
            this.profiles = [];
            this.error = null;
        } catch (failure) {
            this.error = SetupRefusal.of(failure).message;
        } finally {
            this.working = false;
        }
    }

    /** Reads only the chosen profile and hands the shared flow the review. */
    public async read(profile: InstalledImportProfile): Promise<void> {
        const source = this.profileSource;
        if (!source || this.working || this.searching) return;
        this.working = true;
        this.chosenProfile = profile;
        this.error = null;
        const { core } = this.session;
        try {
            await core.send(ContinueImport());
            const imported = await core.query(ReadInstalledImport({ source, profileId: profile.id }));
            await core.send(
                ReviewImport({
                    source,
                    spaces: imported.spaces,
                    passwords: [],
                    extensions: imported.extensions,
                    leftOut: imported.leftOut,
                    title: null,
                }),
            );
            if (this.isReady(source)) {
                await this.openReview(source);
            } else {
                this.error = SetupLabel.importNoSpaceRoom.text;
            }
        } catch (failure) {
            const detail = SetupRefusal.of(failure).message;
            await core.send(FailImport({ source, reason: SetupFailureReason.read, detail })).catch(() => {
                this.error = detail;
            });
        } finally {
            this.working = false;
        }
    }

    public async retry(): Promise<void> {
        if (this.chosenProfile) return this.read(this.chosenProfile);
        if (this.profileSource) await this.choose(this.profileSource);
    }

    private async openReview(source: ImportSource): Promise<void> {
        await this.session.core.send(ShowSetupPlace({ place: SetupSourcePlace({ source }) }));
    }

    // #endregion

    // #region Actions - Review

    public isChosen(source: ImportSource): boolean {
        return this.flow?.selected.includes(source) === true;
    }

    public isReady(source: ImportSource): boolean {
        return this.review?.source === source && this.review.hasIncludedSpaces;
    }

    public status(source: ImportSource): string | null {
        if (!this.isChosen(source)) return null;
        if (this.working && !this.review) return SetupLabel.importReading.text;
        if (!this.isReady(source) || !this.review) return null;
        return this.counts(SetupLabel.importReady, this.spaces.length, this.review.includedTabCount);
    }

    public detail(space: SetupReviewSpace): string {
        const format = TextFormat.shared;
        const count = space.includedTabIds.length;
        const tabs = format.plural({ one: SetupLabel.importOneTab.text, other: SetupLabel.importTabs.text }, count, [
            count,
        ]);
        const destination = space.destinationId
            ? this.session.core.state.space(this.session.workspaceId, space.destinationId)
            : undefined;
        if (destination) return format.format(SetupLabel.importJoinsSpace.text, [destination.settings.name, tabs]);
        const lead = this.spaces.find((candidate) => candidate.source.id === space.source.membership?.primaryId);
        if (lead) return format.format(SetupLabel.importSubSpace.text, [lead.shownName, tabs]);
        return format.format(SetupLabel.importNewSpace.text, [tabs]);
    }

    public isShowing(space: SetupReviewSpace): boolean {
        return this.review?.shownSpaceId === space.source.id;
    }

    public async show(space: SetupReviewSpace): Promise<void> {
        try {
            await this.session.core.send(ShowImportSpace({ sourceSpaceId: space.source.id }));
        } catch (failure) {
            this.error = SetupRefusal.of(failure).message;
        }
    }

    /** Shows an incoming Space from the Spaces step. */
    public async openSpace(space: SetupReviewSpace): Promise<void> {
        const source = this.review?.source;
        if (!source) return;
        try {
            await this.session.core.send(ShowImportSpace({ sourceSpaceId: space.source.id }));
            await this.openReview(source);
        } catch (failure) {
            this.error = SetupRefusal.of(failure).message;
        }
    }

    public reason(item: ImportLeftOut): string {
        return messageOfRejection(item.reason) ?? SetupLabel.unexplained.text;
    }

    private counts(label: SetupLabel, spaces: number, tabs: number): string {
        const format = TextFormat.shared;
        return format.format(label.text, [
            format.plural({ one: SetupLabel.importOneSpace.text, other: SetupLabel.importSpaces.text }, spaces, [
                spaces,
            ]),
            format.plural({ one: SetupLabel.importOneTab.text, other: SetupLabel.importTabs.text }, tabs, [tabs]),
        ]);
    }

    // #endregion

    // #region Actions - Applying

    /** Applies the core's review before finishing the rest of the setup walk. */
    public async apply(): Promise<string | null> {
        const review = this.review;
        if (!review) return null;
        const { core, workspaceId, windowId } = this.session;
        await core.send(BeginImportCommit());
        try {
            await core.send(ImportReviewedSpaces({ workspaceId, windowId }));
        } catch (failure) {
            await core.send(
                FailImport({
                    source: review.source,
                    reason: SetupFailureReason.import,
                    detail: SetupRefusal.of(failure).message,
                }),
            );
            throw failure;
        }
        await core.send(FinishImportCommit({ passwordCount: 0, unsavedPasswordCount: 0 }));
        const summary = core.state.setupFlow?.summary;
        return summary ? this.counts(SetupLabel.importFinished, summary.spaceCount, summary.tabCount) : null;
    }

    // #endregion
}

import { TextFormat, WindowChromeLabel } from "@ohm/contracts";
import { motion } from "@ohm/design";

import type { PresenceOptions } from "../../animation/MotionTypes";
import { Timed } from "../../animation/Timed";
import type { PageFailureSubject } from "./PageFailureSubject";

// #region Types

/** One row of the failure's technical details. */
export interface FailureDetailRow {
    readonly label: string;
    readonly value: string;
}

/** What the failure view is built on, read as it stands now. */
export interface PageFailureSource {
    readonly subject: PageFailureSubject;
}

// #endregion

/**
 * The failed page's view, as the Mac's `BrowserNavigationFailureView` lays it
 * out in its regular layout: the error's symbol, title, message naming the
 * site, and code; what to try; Details, Go Back and Try Again; and the
 * technical details Details shows. The texts and symbol are the core's
 * `NavigationError`'s.
 */
export class PageFailureModel {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    /** The suggestions' mark, as `BrowserNavigationFailureSuggestionRow` shows it. */
    public static readonly suggestionSymbol = "checkmark.circle.fill";

    // #endregion

    // #region Variables

    private readonly source: PageFailureSource;

    /** Whether the technical details show. */
    public showsDetails: boolean;

    public readonly suggestionsTitle = WindowChromeLabel.failureSuggestions.text;
    public readonly codeLabel = WindowChromeLabel.failureErrorCode.text;
    public readonly detailsTitle = WindowChromeLabel.technicalDetails.text;
    public readonly retryTitle = WindowChromeLabel.tryAgain.text;
    public readonly retryHint = WindowChromeLabel.tryAgainHint.text;
    public readonly backTitle = WindowChromeLabel.goBack.text;
    public readonly backHint = WindowChromeLabel.goBackHint.text;

    /** The error's symbol. */
    public get symbol(): string {
        return this.source.subject.failure.error.symbol;
    }

    public get title(): string {
        return this.source.subject.failure.error.title;
    }

    /** The error's message, naming the site where it spells `%@`. */
    public get message(): string {
        return PageFailureModel.textFormat.format(this.source.subject.failure.error.message, [this.host]);
    }

    /** The code a support request quotes. */
    public get code(): string {
        return this.source.subject.failure.error.code;
    }

    /** What to try first, and next. */
    public get suggestions(): readonly string[] {
        const { error } = this.source.subject.failure;
        return [error.primarySuggestion, error.secondarySuggestion];
    }

    public get canGoBack(): boolean {
        return this.source.subject.canGoBack;
    }

    /** What the details button says now, and its symbol. */
    public get detailsButtonTitle(): string {
        return (this.showsDetails ? WindowChromeLabel.hideFailureDetails : WindowChromeLabel.showFailureDetails).text;
    }

    public get detailsButtonSymbol(): string {
        return this.showsDetails ? "chevron.up" : "info.circle";
    }

    /** The Mac's recovery fade for technical details. */
    public get detailsMotion(): PresenceOptions {
        const timing = motion.recovery;
        return { pose: { opacity: 0 }, timing: { ...timing, duration: Timed.reducesMotion() ? 0 : timing.duration } };
    }

    /** The technical details: the address, when the failure has one, the engine's error, and how far loading got. */
    public get detailRows(): readonly FailureDetailRow[] {
        const { failure } = this.source.subject;
        const stage = failure.replacedDocument
            ? WindowChromeLabel.failedAfterContent
            : WindowChromeLabel.failedBeforeContent;
        return [
            ...(failure.url ? [{ label: WindowChromeLabel.failureAddress.text, value: failure.url }] : []),
            { label: WindowChromeLabel.failureErrorDomain.text, value: failure.domain },
            { label: WindowChromeLabel.failureErrorNumber.text, value: String(failure.code) },
            { label: WindowChromeLabel.failureLoadingStage.text, value: stage.text },
        ];
    }

    /** The site the message names: the failed address's host, or the address itself, as `PageFailure.displayHost`. */
    private get host(): string {
        const { url } = this.source.subject.failure;
        if (!url) return WindowChromeLabel.failingSite.text;
        return URL.parse(url)?.hostname || url;
    }

    // #endregion

    // #region Constructors

    /** Shows the failure `source` names, with its details hidden. */
    public constructor(source: PageFailureSource) {
        this.source = source;
        this.showsDetails = $state(false);
    }

    // #endregion

    // #region Actions - Presentation

    /** Lets the page surface take over from the failure in the page's reveal timing. */
    public handoffMotion(passive: boolean): PresenceOptions {
        const timing = motion.contentReveal;
        return {
            pose: { opacity: 0 },
            timing: { ...timing, duration: passive || Timed.reducesMotion() ? 0 : timing.duration },
        };
    }

    // #endregion

    // #region Actions - Answering

    public toggleDetails(): void {
        this.showsDetails = !this.showsDetails;
    }

    public retry(): void {
        this.source.subject.retry();
    }

    public goBack(): void {
        this.source.subject.goBack();
    }

    // #endregion
}

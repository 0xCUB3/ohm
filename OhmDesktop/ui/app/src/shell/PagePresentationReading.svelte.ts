import { untrack } from "svelte";

import { type PagePresentation, PresentPage } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

// #region Types

type Question = Omit<PresentPage, "$kind">;

// #endregion

/** Keeps a page card's latest PresentPage answer while the next one is on its way from the core. */
export class PagePresentationReading {
    // #region Static Variables

    private static readonly answers = new Map<string, PagePresentation>();

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly readQuestion: () => Question;
    private readonly key: string;
    private answered: number;
    private last: PagePresentation | null;

    /** The core's current presentation, or its previous answer while a request is pending. */
    public readonly current: PagePresentation | null;

    // #endregion

    // #region Constructors

    /** Follows the owning page card's question for its lifetime. */
    public constructor(core: OhmKernel, question: () => Question) {
        this.core = core;
        this.readQuestion = question;
        this.answered = $state(0);
        this.last = null;
        this.key = $derived(this.keyOf(this.readQuestion()));
        this.current = $derived.by(() => {
            void this.answered;
            const known = PagePresentationReading.answers.get(this.key);
            if (known) this.last = known;
            return known ?? this.last;
        });
        $effect(() => this.ask());
    }

    // #endregion

    // #region Actions - Reading

    private keyOf(question: Question): string {
        return [
            question.surface?.tag ?? "",
            question.hasPage,
            question.hasNavigationFailure,
            question.hasProcessFailure,
            question.restoresUnloaded,
        ].join("|");
    }

    private ask(): (() => void) | undefined {
        const asked = this.key;
        if (PagePresentationReading.answers.has(asked)) return;
        let current = true;
        void this.core.query(PresentPage(untrack(this.readQuestion))).then((answer) => {
            PagePresentationReading.answers.set(asked, answer.presentation);
            if (current) this.answered += 1;
        });
        return () => {
            current = false;
        };
    }

    // #endregion
}

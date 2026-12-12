<script lang="ts">
    import type { PracticeAction } from "@ohm/contracts";

    import { LayoutMotion } from "../animation/LayoutMotion.svelte";
    import { Presence } from "../animation/Presence";
    import type { Session } from "../Session";
    import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
    import OhmMark from "../shell/OhmMark.svelte";
    import { RovingFocus } from "../shell/RovingFocus";
    import SymbolIcon from "../SymbolIcon.svelte";
    import Fits from "./Fits.svelte";
    import { GettingStartedGuide } from "./GettingStartedGuide.svelte";
    import { GuideStageLayout } from "./GuideStageLayout.svelte";
    import PracticeWindow from "./PracticeWindow.svelte";
    import "../setup/setup.css";
    import "./guide.css";

    /**
     * BrowserGettingStartedView: the guide a first Setup opens, in a saved tab
     * that wears Ohm's icon. A masthead, the chapter picker, and a practice
     * window running the real sidebar over a practice Space that keeps nothing,
     * with the tabs chapter's lessons beside it; one window keeps its identity
     * as its place and width change between chapters.
     */
    let {
        session,
        menuLayer,
        tabId,
    }: {
        session: Session;
        /** The window's menu layer, which the practice window's menus open on. */
        menuLayer: MenuLayer;
        tabId: string;
    } = $props();

    const layout = new GuideStageLayout();
    const guide = $derived(GettingStartedGuide.forTab(session, tabId));
    let practiceWindow: HTMLDivElement | undefined = $state();
    new LayoutMotion({
        element: () => practiceWindow,
        track: () => guide.chapter,
        timing: () => layout.stageTiming,
        leadingOrigin: true,
    });
</script>

{#snippet actionButton(action: PracticeAction)}
    <button
        type="button"
        class={action.isPrimary ? "setup-button primary" : "setup-button secondary"}
        data-testid={guide.actionTestId(action)}
        onclick={() => guide.perform(action)}
    >
        <SymbolIcon name={guide.actionSymbol(action)} size={13} />{guide.actionTitle(action)}
    </button>
{/snippet}

{#snippet actions()}
    {#if guide.groupsLessonActions}
        <span class="guide-actions-group">
            {#each guide.lessonActions as action (action.name)}
                {@render actionButton(action)}
            {/each}
        </span>
    {:else}
        {#each guide.lessonActions as action (action.name)}
            {@render actionButton(action)}
        {/each}
    {/if}
    {#if guide.lessonHint}
        <span class="guide-hint">{guide.lessonHint}</span>
    {/if}
{/snippet}

{#snippet nextButton()}
    <button
        type="button"
        class="setup-button secondary"
        data-testid="guide-next-lesson"
        onclick={() => guide.advanceLesson()}
    >
        {guide.nextLessonTitle}<SymbolIcon name="arrow.right" size={13} />
    </button>
{/snippet}

{#snippet lessonRow()}{@render actions()}<span class="guide-spacer"></span>{@render nextButton()}{/snippet}

{#snippet lessonStack()}{@render actions()}{@render nextButton()}{/snippet}

<section
    class="getting-started"
    aria-label={guide.title}
    data-testid="getting-started"
    {@attach (element) => layout.measure(element)}
>
    <div class="guide-column" style:padding="{layout.padding}px" style:max-width="1240px">
        <header class="guide-masthead">
            <OhmMark size={24} />
            <h1 class="guide-masthead-title">{guide.title}</h1>
            <button type="button" class="guide-plain-button" data-testid="guide-reset" onclick={() => guide.reset()}>
                <SymbolIcon name="arrow.counterclockwise" size={13} />{guide.resetPracticeTitle}
            </button>
        </header>

        <div
            class="guide-chapters"
            {@attach RovingFocus.spaces.attach()}
            role="tablist"
            aria-label={guide.chaptersLabel}
        >
            {#each guide.chapters as option (option.name)}
                <button
                    type="button"
                    role="tab"
                    tabindex="-1"
                    aria-selected={guide.isSelectedChapter(option)}
                    aria-label={option.pickerTitle}
                    data-testid="guide-chapter-{option.name}"
                    class={["forge-card guide-chapter", guide.isSelectedChapter(option) && "selected"]}
                    onclick={() => guide.chooseChapter(option)}
                >
                    <span class="guide-chapter-number">{guide.chapterNumberText(option)}</span>
                    <span class="guide-chapter-title">{option.pickerTitle}</span>
                </button>
            {/each}
        </div>

        <div class="guide-stage" style:height="{layout.stageHeight(guide.chapter)}px">
            {#if guide.chapter.showsLessons}
                <div
                    class="guide-instructions"
                    style:width="{layout.instructionsBoxWidth()}px"
                    style:height="{layout.instructionsBoxHeight()}px"
                    transition:Presence.transition={{ pose: { opacity: 0 }, timing: layout.fadeTiming }}
                >
                    <div class="guide-heading">
                        <h1>{guide.chapter.title}</h1>
                        <p>{guide.chapter.introduction}</p>
                    </div>
                    <div class="guide-lesson">
                        <div class="guide-lesson-label">
                            <span class="guide-caps">{guide.tryItLabel}</span>
                            <span class="guide-count">{guide.lesson.number} / {guide.lessonsCount}</span>
                        </div>
                        <h2>{guide.lessonTitle}</h2>
                        <p>{guide.lessonDetail}</p>
                        <Fits wide={lessonRow} narrow={lessonStack} />
                    </div>
                </div>
            {/if}
            <div
                bind:this={practiceWindow}
                class="guide-window-place"
                style:left="{layout.windowX(guide.chapter)}px"
                style:top="{layout.windowY(guide.chapter)}px"
                style:width="{layout.windowWidth(guide.chapter)}px"
                style:height="{layout.height}px"
            >
                {#if guide.practice}
                    {#key guide.practice}
                        <PracticeWindow
                            practice={guide.practice}
                            {menuLayer}
                            chapter={guide.chapter}
                            width={layout.windowWidth(guide.chapter)}
                        />
                    {/key}
                {/if}
            </div>
        </div>

        <footer class="guide-footer">
            <span>{guide.footerNote}</span>
            {#if guide.nextChapter}
                <button
                    type="button"
                    class="guide-plain-button"
                    data-testid="guide-next-chapter"
                    onclick={() => guide.advanceChapter()}
                >
                    {guide.nextChapterTitle}<SymbolIcon name="arrow.right" size={13} />
                </button>
            {:else}
                <strong>{guide.staysInSavedTabsNote}</strong>
            {/if}
        </footer>
    </div>
</section>

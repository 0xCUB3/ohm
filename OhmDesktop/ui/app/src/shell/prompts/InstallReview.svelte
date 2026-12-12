<script lang="ts">
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { DefaultMotion } from "../DefaultMotion";
    import type { ExtensionInstallReview } from "./ExtensionInstallReview";
    import type { ExtensionReviewModel } from "./ExtensionReviewModel.svelte";

    /**
     * One install's review, as the Mac's BrowserChromeWebStoreInstallView
     * shows it in each stage, in the core's words: its heading and what the
     * core says under it, the download's progress while it arrives, and while
     * it asks, the package's artwork, the Space it installs in, its version,
     * the caution, the access it asks for with the choice to hold its site
     * access back, and the Spaces a copy may go to; then its buttons, in the
     * core's order.
     */
    let { model, review }: { model: ExtensionReviewModel; review: ExtensionInstallReview } = $props();
</script>

<div
    class="sheet extension-review"
    role="dialog"
    aria-modal="true"
    aria-labelledby="ohm-review-{review.key}-title"
    tabindex="-1"
    onkeydown={(event) => model.keyDown(event, review)}
    {@attach model.hold()}
    in:DefaultMotion.transition|global={{ pose: { opacity: 0, scale: 1.04 } }}
    out:DefaultMotion.transition|global={{ pose: { opacity: 0, scale: 0.98 }, going: true }}
>
    <div class="sheet-body">
        <div class="extension-review-header">
            <span class="extension-icon large">
                {#if model.icon}
                    <img src={model.icon} alt="" />
                {:else}
                    <SymbolIcon name="puzzlepiece.extension" size={22} />
                {/if}
            </span>
            <div>
                <h2 class="sheet-title" id="ohm-review-{review.key}-title">{review.title}</h2>
                {#if review.verifiedPackage}
                    <span class="extension-verified">
                        <SymbolIcon name="checkmark.seal.fill" size={12} />
                        {review.verifiedPackage}
                    </span>
                {/if}
            </div>
        </div>
        {#each review.paragraphs as paragraph, index (index)}
            <p class="sheet-message">{paragraph}</p>
        {/each}
        {#if model.progress !== null}
            <div
                class="extension-progress"
                role="progressbar"
                aria-valuenow={Math.round(model.progress * 100)}
                aria-valuemin={0}
                aria-valuemax={100}
            >
                <span class="extension-progress-track"><span style:width="{model.progress * 100}%"></span></span>
            </div>
        {/if}
        {#if review.consent}
            {@const consent = review.consent.surface}
            <div class="extension-question">
                <dl class="extension-facts">
                    <dt>{consent.installInLabel}</dt>
                    <dd>{consent.destination}</dd>
                    <dt>{consent.versionLabel}</dt>
                    <dd>{consent.version}</dd>
                </dl>
                <p class="extension-caution">{consent.caution}</p>
                <button
                    type="button"
                    class="extension-disclosure"
                    aria-expanded={model.accessOpen}
                    onclick={() => model.toggleAccess()}
                >
                    <SymbolIcon name={model.accessOpen ? "chevron.down" : "chevron.right"} size={10} />
                    <SymbolIcon name="hand.raised.fill" size={12} />
                    {consent.accessDisclosure}
                </button>
                {#if model.accessOpen}
                    <div class="extension-access">
                        <strong>{consent.accessHeading}</strong>
                        <ul>
                            {#each consent.access as entry, index (index)}<li>{entry}</li>{/each}
                        </ul>
                        {#if consent.withholdLabel}
                            <label class="extension-withhold">
                                <input type="checkbox" bind:checked={review.choice.withholdsSiteAccess} />
                                {consent.withholdLabel}
                            </label>
                        {/if}
                    </div>
                {/if}
                {#if review.destinations.length > 0}
                    <div class="extension-other-spaces">
                        <button
                            type="button"
                            class="sheet-button"
                            aria-expanded={model.copiesOpen}
                            onclick={() => model.toggleCopies()}
                        >
                            {consent.copiesLabel}
                        </button>
                    </div>
                    {#if model.copiesOpen}
                        <div class="extension-spaces" role="group" aria-label={consent.copiesLabel}>
                            {#each review.destinations as destination (destination.spaceId)}
                                <label class="extension-space">
                                    <input
                                        type="checkbox"
                                        checked={review.choice.copiesTo(destination.spaceId)}
                                        onchange={() => review.choice.toggleCopy(destination.spaceId)}
                                    />
                                    {destination.label}
                                </label>
                            {/each}
                        </div>
                    {/if}
                {/if}
            </div>
        {/if}
    </div>
    {#if review.buttons.length > 0}
        {#key review.stageKey}
            <div class="sheet-actions">
                {#each review.buttons as button, index (index)}
                    <button
                        type="button"
                        class={["sheet-button", button.isDefault && "primary"]}
                        aria-label={button.accessibilityTitle}
                        disabled={!model.accepts(review)}
                        onpointerdown={(event) => model.beginPress(event, review)}
                        onpointerup={(event) => model.finishPress(event, review, button)}
                        onkeydown={(event) => model.pressFocused(event, review, button)}
                        onclick={(event) => model.activate(event, review, button)}
                    >
                        {button.title}
                    </button>
                {/each}
            </div>
        {/key}
    {/if}
</div>

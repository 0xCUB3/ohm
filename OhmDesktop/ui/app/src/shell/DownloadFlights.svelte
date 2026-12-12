<script lang="ts">
    import type { DownloadState } from "@ohm/contracts";

    import type { Downloads } from "../Downloads.svelte";
    import type { UtilityPresentation } from "../utilities/UtilityPresentation.svelte";
    import { DownloadFlightsModel } from "./DownloadFlightsModel.svelte";
    import FlyingFile from "./FlyingFile.svelte";

    /**
     * The Mac's download feedback: a download that starts in the window in use
     * flies as a file from the page into the sidebar's lists button, on an arc,
     * shrinking as it goes, and the button takes it in. Where the button isn't on
     * show, or under Reduce Motion, "Download started" says so instead.
     */
    let {
        downloads,
        profileId,
        shows,
        utilities,
        completionProfileId,
        files,
    }: {
        downloads: readonly DownloadState[];
        /** The profile of the Space the window shows, whose downloads it answers for. */
        profileId: string | null;
        /** Whether the window may show feedback: in use, with no palette over it. */
        shows: boolean;
        utilities: UtilityPresentation | null;
        completionProfileId: string | null;
        files: Downloads | null;
    } = $props();

    const model = new DownloadFlightsModel({
        get downloads() {
            return downloads;
        },
        get profileId() {
            return profileId;
        },
        get utilities() {
            return utilities;
        },
        get completionProfileId() {
            return completionProfileId;
        },
        get files() {
            return files;
        },
        get shows() {
            return shows;
        },
    });
</script>

<div class="spoken-status" role="status">
    {#if model.announcement}
        {#key model.announcement}<span>{model.startedLabel}</span>{/key}
    {/if}
</div>
<div class="download-flights" aria-hidden="true">
    {#each model.flights as flight (flight.id)}
        <FlyingFile path={flight.path} onLanded={() => model.land(flight.id)} />
    {/each}
</div>

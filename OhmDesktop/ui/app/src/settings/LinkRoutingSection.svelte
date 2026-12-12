<script lang="ts">
    import { untrack } from "svelte";

    import { LinkRouteLabel, SpaceWell } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { Button, Picker, Row, Toggle } from "./controls";
    import type { LinkRoutes } from "./LinkRoutes";
    import { LinkRoutingModel } from "./LinkRoutingModel.svelte";

    let { routes }: { routes: LinkRoutes } = $props();

    const routing = new LinkRoutingModel(untrack(() => routes));
    const uid = $props.id();
</script>

{#each routing.current as route, index (route.id)}
    <Toggle
        title={LinkRouteLabel.enableRoute.text}
        checked={route.isEnabled}
        onChange={(isEnabled) => routing.edit(route.id, { isEnabled })}
    />
    <Picker
        title={LinkRouteLabel.url.text}
        value={route.match}
        choices={LinkRoutingModel.matches}
        onChange={(match) => routing.edit(route.id, { match })}
    />
    <Row title={SpaceWell.pattern.title} htmlFor={uid + "-pattern-" + route.id}>
        <input
            id={uid + "-pattern-" + route.id}
            class="settings-route-pattern"
            type="text"
            value={route.pattern}
            onchange={(event) => routing.edit(route.id, { pattern: event.currentTarget.value })}
            onkeydown={(event) => routing.finishPattern(event)}
        />
    </Row>
    <Picker
        title={LinkRouteLabel.openInSpace.text}
        value={route.destinationSpaceId}
        choices={routing.destinations}
        onChange={(destinationSpaceId) => routing.edit(route.id, { destinationSpaceId })}
    />
    <Toggle
        title={LinkRouteLabel.includeInternalLinks.text}
        checked={route.includesInternalLinks}
        onChange={(includesInternalLinks) => routing.edit(route.id, { includesInternalLinks })}
    />
    <Row title={LinkRouteLabel.routeActions.text}>
        <button
            class="settings-icon-button"
            aria-label={LinkRouteLabel.moveRouteUp.text}
            disabled={!routing.canMoveUp(index)}
            onclick={() => routing.move(route.id, -1)}
        >
            <SymbolIcon name="arrow.up" size={14} />
        </button>
        <button
            class="settings-icon-button"
            aria-label={LinkRouteLabel.moveRouteDown.text}
            disabled={!routing.canMoveDown(index)}
            onclick={() => routing.move(route.id, 1)}
        >
            <SymbolIcon name="arrow.down" size={14} />
        </button>
        <button
            class="settings-icon-button"
            aria-label={LinkRouteLabel.deleteRoute.text}
            onclick={() => routing.remove(route.id)}
        >
            <SymbolIcon name="trash" size={14} />
        </button>
    </Row>
{:else}
    <Row title={LinkRouteLabel.noRoutes.text} />
{/each}
<div class="settings-row">
    <Button onClick={() => routing.add()}>
        <SymbolIcon name="plus" size={13} />
        {LinkRouteLabel.newRoute.text}
    </Button>
</div>

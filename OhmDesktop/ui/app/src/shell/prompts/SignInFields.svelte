<script lang="ts">
    import { untrack } from "svelte";

    import type { SheetFields } from "./SheetFields";

    /**
     * A sign-in's user name and password, named as the core names them, as
     * the Mac's alert holds an `NSTextField` and an `NSSecureTextField`. What
     * the person types stays in the fields themselves (`SheetFields`); the
     * password is masked and kept from any autocomplete history.
     */
    let {
        fields,
        usernameLabel,
        passwordLabel,
    }: { fields: SheetFields; usernameLabel: string; passwordLabel: string } = $props();

    const username = untrack(() => fields.usernameField());
    const password = untrack(() => fields.passwordField());
</script>

<input
    class="sheet-field"
    placeholder={usernameLabel}
    aria-label={usernameLabel}
    autocomplete="off"
    autocapitalize="off"
    spellcheck="false"
    data-autofocus
    {@attach username}
/>
<input
    class="sheet-field"
    type="password"
    placeholder={passwordLabel}
    aria-label={passwordLabel}
    autocomplete="off"
    {@attach password}
/>

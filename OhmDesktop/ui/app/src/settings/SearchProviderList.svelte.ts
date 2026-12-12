import type { Attachment } from "svelte/attachments";
import { SvelteSet } from "svelte/reactivity";

import {
    type BuiltInSearchProvider,
    RemoveSearchProvider,
    ResetSearchProviders,
    type SearchProvider,
    SearchProviderKind,
    SearchProviderOption,
    SetSearchOption,
    SetSearchProviderEnabled,
    SettingsLabel,
} from "@ohm/contracts";

import type { Session } from "../Session";
import { WindowQuestions } from "../shell/questions/WindowQuestions.svelte";
import type { Choice } from "./controls";
import { RestoreSearchProvidersQuestion } from "./RestoreSearchProvidersQuestion";
import { SearchProviderDraft } from "./SearchProviderDraft.svelte";
import { SettingsIntent } from "./SettingsIntent";

/**
 * Every search provider the device offers (`SettingsSurface.searchProviders`),
 * as the Mac's BrowserSearchProvidersSettingsSection lists them: one group
 * for each kind, each provider closed to its icon, main shortcut and the
 * switch that offers a built-in to Tab until the person opens it to its
 * options and the buttons that edit or remove it; then Add Provider… and
 * Restore Defaults…. It holds the provider being edited, which the editor
 * sheet shows.
 */
export class SearchProviderList {
    // #region Static Variables

    /** The kinds, in the order their groups stand and the editor's menu lists them. */
    public static readonly kinds = SearchProviderKind.all;

    /** Where a provider's search address puts the words searched for. */
    private static readonly placeholder = "%s";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly intents: SettingsIntent;

    /** The providers the person opened, by name; every one starts closed. */
    private readonly expandedNames = new SvelteSet<string>();

    /** The provider the editor sheet shows, or null while none is edited. */
    public editing = $state<SearchProviderDraft | null>(null);

    public readonly addTitle = SettingsLabel.addProviderEllipsis.text;
    public readonly restoreTitle = SettingsLabel.restoreDefaultsEllipsis.text;
    public readonly removeTitle = SettingsLabel.remove.text;
    public readonly automaticTitle = SettingsLabel.automatic.text;
    public readonly kindChoices = SearchProviderList.kinds;

    /** How the search address takes the words searched for, under the editor's fields. */
    public readonly placeholderHint = SettingsLabel.searchWordsPlaceholder.text.replace(
        "%@",
        () => SearchProviderList.placeholder,
    );

    /** Every provider as the device searches with it, the built-ins first. */
    private get providers(): readonly SearchProvider[] {
        return this.session.state.search?.providers ?? [];
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        this.intents = new SettingsIntent(session);
    }

    // #endregion

    // #region Actions - Reading

    /** The providers of `kind`, in the order Settings lists them. */
    public of(kind: SearchProviderKind): readonly SearchProvider[] {
        return this.providers.filter((provider) => provider.kind.name === kind.name);
    }

    /** Whether the person opened `provider` to its options. */
    public isExpanded(provider: SearchProvider): boolean {
        return this.expandedNames.has(provider.name);
    }

    /** Whether the palette offers `provider` to Tab, as the core keeps it. */
    public isEnabled(provider: SearchProvider): boolean {
        return this.session.state.search?.enabled.some((enabled) => enabled.name === provider.name) ?? false;
    }

    /** Whether `provider` is the default search, which stays offered. */
    public isDefault(provider: SearchProvider): boolean {
        return this.session.state.search?.default.name === provider.name;
    }

    /** What the button that edits `provider` says. */
    public editTitle(provider: SearchProvider): string {
        return provider.builtIn ? SettingsLabel.editShortcuts.text : SettingsLabel.editEllipsis.text;
    }

    /** The value the person set for `option` of `provider`, or null for its default. */
    public valueOf(option: SearchProviderOption, provider: BuiltInSearchProvider): string | null {
        const settings = this.session.state.search?.catalog.builtIns.find(
            (kept) => kept.provider.name === provider.name,
        );
        return settings?.options.find((setting) => setting.option.name === option.name)?.value ?? null;
    }

    /** Whether the switch option `option` of `provider` is on. */
    public isOn(option: SearchProviderOption, provider: BuiltInSearchProvider): boolean {
        return this.valueOf(option, provider) === SearchProviderOption.on;
    }

    /**
     * The values a menu option offers, as the Mac's BrowserSearchProviderOptionRow
     * lists them: Automatic first where it names places, the option's own choices,
     * the first of which is its default, then the places it names.
     */
    public choicesOf(option: SearchProviderOption): readonly Choice<string | null>[] {
        const automatic = option.locales.length > 0 ? [{ value: null, label: this.automaticTitle }] : [];
        const choices = option.choices.map((choice, at) => ({
            value: at === 0 ? null : choice.name,
            label: choice.title,
        }));
        const places = option.locales.map((code) => ({
            value: code.code,
            label: this.placeTitle(option, code.locale),
        }));
        return [...automatic, ...choices, ...places];
    }

    /** A place as this device names it: its region for a country or store, else its language and region. */
    private placeTitle(option: SearchProviderOption, locale: string): string {
        const region = new Intl.Locale(locale).region;
        if (option.namesRegions && region)
            return new Intl.DisplayNames(undefined, { type: "region" }).of(region) ?? locale;
        return new Intl.DisplayNames(undefined, { type: "language" }).of(locale) ?? locale;
    }

    // #endregion

    // #region Actions - Editing

    /** Opens or closes `provider` to its options. */
    public toggle(provider: SearchProvider): void {
        if (this.expandedNames.has(provider.name)) this.expandedNames.delete(provider.name);
        else this.expandedNames.add(provider.name);
    }

    /** Offers the built-in `provider` to Tab or stops offering it. */
    public setEnabled(provider: BuiltInSearchProvider, isEnabled: boolean): void {
        this.intents.send(SetSearchProviderEnabled({ provider, isEnabled }));
    }

    /** Sets `option` of `provider` to `value`, or back to its default with null. */
    public setOption(option: SearchProviderOption, provider: BuiltInSearchProvider, value: string | null): void {
        this.intents.send(SetSearchOption({ provider, option, value }));
    }

    /** Sets a switch option on or off. */
    public setSwitch(option: SearchProviderOption, provider: BuiltInSearchProvider, isOn: boolean): void {
        this.setOption(option, provider, isOn ? SearchProviderOption.on : null);
    }

    /** Keeps what the person typed for a text option once they leave its field, nothing while it is empty. */
    public commitText(option: SearchProviderOption, provider: BuiltInSearchProvider, text: string): void {
        const trimmed = text.trim();
        if (trimmed === (this.valueOf(option, provider) ?? "")) return;
        this.setOption(option, provider, trimmed.length === 0 ? null : trimmed);
    }

    /** Removes the provider the person added with identity `id`. */
    public remove(id: string): void {
        this.intents.send(RemoveSearchProvider({ id }));
    }

    /** Opens the editor on `provider`. */
    public edit(provider: SearchProvider): void {
        this.editing = SearchProviderDraft.editing(this.session, provider);
    }

    /** Opens the editor on a new provider. */
    public add(): void {
        this.editing = SearchProviderDraft.adding(this.session);
    }

    /** Saves the provider being edited, closing the editor once the core keeps it. */
    public async save(): Promise<void> {
        const draft = this.editing;
        if (draft && (await draft.save()) && this.editing === draft) this.editing = null;
    }

    /** Removes the provider being edited, which the person added, and closes the editor. */
    public removeEditing(): void {
        const draft = this.editing;
        if (!draft) return;
        this.remove(draft.id);
        this.editing = null;
    }

    /** Shows the editor sheet modally, and closes it once the editor goes. */
    public present(): Attachment<HTMLDialogElement> {
        return (dialog) => {
            dialog.showModal();
            return () => dialog.close();
        };
    }

    /** Takes the kind the editor's menu chose by name for the provider being edited. */
    public chooseKind(draft: SearchProviderDraft, name: string): void {
        const kind = SearchProviderList.kinds.find((candidate) => candidate.name === name);
        if (kind) draft.chooseKind(kind);
    }

    /** Closes the editor without saving. */
    public dismiss(): void {
        this.editing = null;
    }

    /** Asks before the built-in providers go back to how they ship. */
    public askToRestore(): void {
        WindowQuestions.of(this.session)?.ask(new RestoreSearchProvidersQuestion(this));
    }

    /** Puts the built-in providers back as they ship; providers the person added stay. */
    public restoreDefaults(): void {
        this.intents.send(ResetSearchProviders());
    }

    // #endregion
}

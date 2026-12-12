import { SplitColumnLayout } from "./SplitColumnLayout";

/**
 * BrowserSplitCardIdentities: which card each member is drawn in, and whether
 * the last change to the members settles with the row's motion. A card keeps
 * its member for the life of the row, so a tab joining, leaving or moving
 * leaves the other cards where they are; a lone card is the exception, and
 * another tab shown alone takes it over, as a tab switch outside a split
 * always has, landing at once.
 */
export class CardIdentities {
    // #region Variables

    private identities: Map<string, string>;
    private last: readonly string[];
    private shouldSettle: boolean;

    /** Whether the last change to the members settles with the row's motion. */
    public get settles(): boolean {
        return this.shouldSettle;
    }

    // #endregion

    // #region Constructors

    /** Starts a row without retained card identities. */
    public constructor() {
        this.identities = new Map();
        this.last = [];
        this.shouldSettle = true;
    }

    // #endregion

    // #region Actions - Cards

    /** Keeps each surviving member in its existing card. */
    public cards(members: readonly string[]): ReadonlyMap<string, string> {
        if (SplitColumnLayout.sameMembers(members, this.last)) return this.identities;
        const next = new Map<string, string>();
        for (const member of members) {
            const card = this.identities.get(member);
            if (card) next.set(member, card);
        }
        if (members.length === 1 && this.last.length === 1 && next.size === 0) {
            const card = this.identities.values().next().value;
            if (card) next.set(members[0], card);
        }
        const taken = new Set(next.values());
        for (const member of members) {
            if (next.has(member)) continue;
            // A tab whose own identity a lone card already wears takes a new one.
            const card = taken.has(member) ? crypto.randomUUID() : member;
            next.set(member, card);
            taken.add(card);
        }
        const old = this.last;
        this.shouldSettle =
            !(old.length === 1 || members.length === 1) || old.some((member) => members.includes(member));
        this.identities = next;
        this.last = [...members];
        return next;
    }

    // #endregion
}

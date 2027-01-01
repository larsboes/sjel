/** The records that the owner saw while sorting and left where they are. This device does not ask again for some weeks. */
export const ASK_AGAIN = 30;
const DAY = 86_400_000;
export type Seen = Record<string, number>;

const store = (kind: string) => `sjel-sorted-${kind}`;
export function readSeen(kind: string, now = Date.now()): Seen {
	try {
		const seen = JSON.parse(localStorage.getItem(store(kind)) ?? '{}') as Seen;
		return Object.fromEntries(Object.entries(seen).filter(([, at]) => now - at < ASK_AGAIN * DAY));
	} catch {
		return {};
	}
}
export function writeSeen(kind: string, seen: Seen): void {
	try {
		localStorage.setItem(store(kind), JSON.stringify(seen));
	} catch {
		// Without a store the next round only asks for all of them.
	}
}
/** What is left to sort. When nothing is, a new round starts with all. */
export function leftToSort<T extends { id: string }>(cards: T[], seen: Seen): T[] {
	const left = cards.filter(({ id }) => !(id in seen));
	return left.length ? left : cards;
}

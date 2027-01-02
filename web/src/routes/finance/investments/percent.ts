import { formatPct, toNumber } from '#lib/finance-format.js';

/** A change in percent with a true minus. A dash stands for a figure that nobody has. */
export const change = (value: string | null | undefined) => formatPct(value).replace('-', '−');

/** In how many falls of world shares a theme lost more than they did, and its deepest one. */
export function falls(theme: readonly (string | null)[], world: readonly string[]) {
	const known = theme.flatMap((value, i) => (value === null ? [] : [{ own: toNumber(value)!, world: toNumber(world[i])!, i }]));
	const worst = known.reduce<(typeof known)[number] | undefined>((a, b) => (!a || b.own < a.own ? b : a), undefined);
	return { of: known.length, deeper: known.filter((k) => k.own < k.world).length, worst };
}

/** A figure beside the one it replaces. */
export const instead = (now: string, before: string) => (now === before ? `still ${change(now)}` : `${change(now)} instead of ${change(before)}`);

import type { Idea } from '#lib/server/finance/ideas.js';
import type { Depends, FinanceThemes, UnifiedHolding } from '#lib/server/overview/finance.js';

export type GroupKey = keyof Depends;
export const GROUPS = ['sector', 'region', 'currency'] as const satisfies readonly GroupKey[];
type Theme = FinanceThemes['themes'][number];
export type Holder = { name: string; /** Null when only a part of the company belongs here. */ pct: string | null; href: string };

/** The place of a holding on the page. A number would lead elsewhere after the order changes. */
export const holdingId = (name: string) => 'holding-' + name.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '-').replace(/^-|-$/g, '');

/** The holdings behind a sector, a region or a currency, in the order of the list of holdings. */
export function holders(isins: readonly string[], holdings: readonly UnifiedHolding[]): Holder[] {
	return holdings.flatMap((h) => {
		const inside = h.positions.filter((p) => isins.includes(p.isin));
		if (!inside.length) return [];
		return [{ name: h.name, pct: inside.length === h.positions.length ? (h.exposurePct ?? h.sharePct) : null, href: `#${holdingId(h.name)}` }];
	});
}

/** What a holding depends on, such as shipping, norway and USD. */
export const factsOf = (holding: UnifiedHolding, depends: Depends | null) =>
	GROUPS.flatMap((key) => (depends?.[key].rows ?? []).filter((r) => holding.positions.some((p) => r.isins.includes(p.isin))).map((r) => ({ key, name: r.name })));

/** The part of the securities that belongs to a theme. Undefined when none names its sector or region. */
export function rowOf(theme: Theme | undefined, depends: Depends | null) {
	for (const key of ['sector', 'region'] as const) {
		const row = theme?.[key] && depends?.[key].rows.find((r) => r.name === theme[key]);
		if (row) return row;
	}
}

/** The theme that measures a holding best: its sector before its region. */
export function themeOf(holding: UnifiedHolding, depends: Depends | null, themes: FinanceThemes | null): Theme | undefined {
	const facts = factsOf(holding, depends);
	for (const key of ['sector', 'region'] as const)
		for (const fact of facts)
			if (fact.key === key) {
				const theme = themes?.themes.find((t) => t[key] === fact.name);
				if (theme) return theme;
			}
}

/** The ideas of the owner that are measured by a theme of this holding. */
export const ideasOf = (holding: UnifiedHolding, ideas: readonly Idea[], themes: FinanceThemes | null, depends: Depends | null) =>
	ideas.filter((idea) => {
		const row = idea.theme && rowOf(themes?.themes.find((t) => t.key === idea.theme), depends);
		return row && holding.positions.some((p) => row.isins.includes(p.isin));
	});

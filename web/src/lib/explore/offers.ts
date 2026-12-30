import type { Answer, Change } from '#lib/server/records/actions.js';
import type { ModelAction, Offered } from '#lib/server/records/model.js';
import { formatRange } from '#lib/trips/time.js';
import type { ExploreLink, ExploreNode } from './types.js';

type Asked = ModelAction['params'][number];
/** One button for a record: an action of the model, with its value when the model lists the choices. */
export type Offer = {
	id: string;
	label: string;
	action: string;
	values: Record<string, string>;
	/** For one choice of several: the record has it now. */
	current?: boolean;
	/** What the choices are about, such as the verdict. */
	group?: string;
	/** What the owner chooses first. */
	asks?: Asked;
};
export type Preview = { revision: string; line: string };
export type { Answer, Offered };

/** More buttons than these go into the menu. The choices of one action count as one. */
export const QUIET = 2;
const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);

/** What the model allows for this record in its state now. The choice that takes a value away comes last. */
export function offersFor({ kind, state }: ExploreNode, offered: Offered): Offer[] {
	const known = offered[kind];
	if (!known || !state) return [];
	const last: Offer[] = [];
	const offers = known.actions.flatMap(({ name: action, label, when, params }): Offer[] => {
		if (!Object.entries(when).every(([field, allowed]) => allowed.includes(state[field] ?? ''))) return [];
		const asks = params.find((param) => param.required);
		if (!asks) return [{ id: action, label, action, values: {} }];
		if (!asks.choices) return [{ id: action, label, action, values: {}, asks }];
		const now = state[asks.name] ?? '';
		if (now && asks.choices.includes('')) last.push({ id: action, label: `No ${asks.label.toLowerCase()}`, action, values: { [asks.name]: '' } });
		return asks.choices
			.filter(Boolean)
			.map((value) => ({ id: `${action}:${value}`, label: upper(value), action, values: { [asks.name]: value }, current: value === now, group: asks.label }));
	});
	return [...offers, ...last];
}

/** The trips that can take this place: the next one first, then those without a day, then the past. */
export function tripsFor(place: string, nodes: ExploreNode[], links: ExploreLink[], today: string): ExploreNode[] {
	const taken = new Set(links.filter((link) => link.to === place && ['saved', 'stop', 'alternative'].includes(link.relation)).map((link) => link.from));
	const group = ({ start, end }: ExploreNode) => (!start ? 1 : (end ?? start) >= today ? 0 : 2);
	const by = (a: ExploreNode, b: ExploreNode) => (a.start ?? '').localeCompare(b.start ?? '') * (group(a) === 2 ? -1 : 1) || a.label.localeCompare(b.label);
	return nodes.filter((node) => node.kind === 'trip' && !node.sample && !taken.has(node.id)).sort((a, b) => group(a) - group(b) || by(a, b));
}

/** One line for what a change does, such as `Verdict: Maybe → Go`. `nameOf` finds the name of a record by its ID. */
export function describe(changes: Change[], unset: Record<string, string>, nameOf: (id: string) => string | undefined): string {
	const say = (value: unknown): string =>
		typeof value !== 'string' ? String(value) : /^\d{4}-\d\d-\d\d$/.test(value) ? formatRange(value, value) : (nameOf(value) ?? upper(value));
	return changes
		.flatMap(({ fields }) => fields)
		.map(({ name, label, before, after }) => {
			if (Array.isArray(before ?? after) && Array.isArray(after ?? before)) {
				const [was, is] = [before ?? [], after ?? []] as [unknown[], unknown[]];
				const parts = [...is.filter((one) => !was.includes(one)).map((one) => `+ ${say(one)}`), ...was.filter((one) => !is.includes(one)).map((one) => `− ${say(one)}`)];
				return `${label}: ${parts.join(', ')}`;
			}
			const [from, to] = [before ?? unset[name] ?? 'none', after ?? unset[name] ?? 'none'].map((one) => (one === 'none' ? one : say(one)));
			return `${label}: ${from} → ${to}`;
		})
		.join(' · ');
}

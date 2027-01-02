/** The shortlist: reading one typed line, and putting a choice into the plan. */
import { findItem } from './apply.js';
import { ITEM_KIND, ownKind, shortlistKinds } from './custom.js';
import { blankItem, blankOption, type Operation, type Option, type OptionKind, type Plan } from './model.js';
import { editMoney, formatMoney, parseMoney } from './money.js';
import { daysBetween, isTime } from './time.js';

export const hostOf = (url: string) => URL.parse(url)?.hostname.replace(/^www\./, '') ?? '';

/**
 * Reads a link, a price with its currency, a duration and times out of one line, such as
 * `Night train https://example.org €89 12 h`. What it is not sure about stays in the name, so no text is lost.
 */
export function parseOption(line: string, id: string, kind: OptionKind, plan: Pick<Plan, 'currency'>, today: string): Option {
	let rest = ` ${line.replace(/\s+/g, ' ')} `;
	const take = (pattern: RegExp) => {
		const match = pattern.exec(rest);
		if (match) rest = `${rest.slice(0, match.index)} ${rest.slice(match.index + match[0].length)}`;
		return match;
	};
	const link = take(/\bhttps?:\/\/\S+/);
	const url = link && URL.parse(link[0]) ? link[0] : '';
	if (link && !url) rest += link[0];

	const changes: Partial<Option> = { kind, url };
	const NUMBER = String.raw`(\d+(?:[.,]\d{1,2})?)(?![\d.,]*\d)`;
	const UP_TO = String.raw`(?:\s?[-–]\s?${NUMBER})?`;
	const SIGN = '€|£|EUR|USD|GBP|CHF|CNY|DKK|SEK|KGS';
	const signs: Record<string, string> = { '€': 'EUR', '£': 'GBP' };
	const before = rest;
	// A number with a gap, such as `1 299 €`, is not read, because half of it would be a wrong price.
	const price = take(new RegExp(String.raw`(?<=\s)(${SIGN})\s?${NUMBER}${UP_TO}(?=\s)(?!\s\d{3}(?!\d))(?!\s(?:h|min)\s)`)) ?? take(new RegExp(String.raw`(?<=\s)(?<!\d\s)${NUMBER}${UP_TO}\s?(${SIGN})(?=\s)`));
	if (price) {
		const [sign, amount, upper] = /^\d/.test(price[1]!) ? [price[3]!, price[1]!, price[2]] : [price[1]!, price[2]!, price[3]];
		const currency = signs[sign] ?? sign;
		try {
			changes.price_minor = parseMoney(amount, currency);
			const max = upper ? parseMoney(upper, currency) : null;
			if (max !== null && max < changes.price_minor!) throw new Error();
			changes.price_max_minor = max;
			changes.currency = currency;
		} catch {
			rest = before;
			delete changes.price_minor;
		}
	}
	const clock = take(/(?<=\s)(\d{1,2}:\d{2})\s?[-–]\s?(\d{1,2}:\d{2})(?=\s)/);
	if (clock) {
		const [time, end_time] = [clock[1]!.padStart(5, '0'), clock[2]!.padStart(5, '0')];
		if (isTime(time) && isTime(end_time)) Object.assign(changes, { time, end_time });
		else rest += clock[0];
	}
	const long = take(/(?<=\s)(\d{1,3})\s?h(?:\s?([0-5]?\d)\s?(?:m|min)?)?(?=\s)/) ?? take(/(?<=\s)()(\d{1,3})\s?min(?=\s)/);
	if (long) changes.minutes = Number(long[1] || 0) * 60 + Number(long[2] || 0);
	if (price || long) changes.noted_on = today;
	changes.title = rest.replace(/\s+/g, ' ').trim().slice(0, 200) || hostOf(url);
	return blankOption(id, plan, changes);
}

/** Reads `45`, or `45-90` for a range. */
export function parsePrice(text: string, currency: string): Pick<Option, 'price_minor' | 'price_max_minor'> {
	const [low = '', high, more] = text.split(/[-–]/);
	const price_minor = parseMoney(low, currency);
	const price_max_minor = high === undefined ? null : parseMoney(high, currency);
	if (more !== undefined || (high !== undefined && (price_minor === null || price_max_minor === null || price_max_minor < price_minor)))
		throw new Error('Write a range with the lower price first, such as 45-90.');
	return { price_minor, price_max_minor: price_max_minor === price_minor ? null : price_max_minor };
}
/** The text for the field, such as `45.00–90.00`. */
export const editPrice = ({ price_minor: from, price_max_minor: to, currency }: Pick<Option, 'price_minor' | 'price_max_minor' | 'currency'>): string =>
	[editMoney(from, currency), from !== null && to !== null && to > from ? editMoney(to, currency) : ''].filter(Boolean).join('–');

/** `€45`, or `€45–90` for a range. An upper price below the lower one is a leftover, so it does not show. */
export function priceText(option: Pick<Option, 'price_minor' | 'price_max_minor' | 'currency'>): string {
	const { price_minor: from, price_max_minor: to, currency } = option;
	if (from === null) return '';
	// Only the first one needs the sign of the currency.
	return to !== null && to > from ? `${formatMoney(from, currency)}–${formatMoney(to, currency).replace(/^\D+/, '')}` : formatMoney(from, currency);
}

type Target = { dayId: string; itemId: string; sourceId: string; /** Of a stay. */ nights: number; /** The price in the plan. The one of the entry can be per night. */ cost: number | null };
/** The operations that put a choice on a day. Its values are copied, so the entry and the plan can change on their own. */
export function chooseOption(plan: Pick<Plan, 'sources' | 'custom'>, option: Option, to: Target): Operation[] {
	if (option.kind === 'route') throw new Error('A route goes on all days.');
	const stays = option.kind === 'stay';
	const overnight = option.time !== null && option.end_time !== null && option.end_time < option.time;
	const range = option.price_max_minor !== null ? priceText(option) : '';
	const age = option.noted_on && to.cost !== null ? `Price noted on ${[option.noted_on, range, option.price_note].filter(Boolean).join(', ')}.` : '';
	const own = ownKind(plan, option);
	// Quoted needs a source, and that is the page with the price.
	const known = plan.sources.find((s) => s.url === option.url);
	const quoted = option.state === 'quoted';
	const item = blankItem(to.itemId, option, {
		kind: own?.like ?? ITEM_KIND[option.kind],
		...(own && { custom_kind: own.id }),
		...(option.google_place_id && { google_place_id: option.google_place_id }),
		...(option.fields && { fields: { ...option.fields } }),
		title: option.title,
		location: option.location,
		destination: option.destination,
		time: option.time,
		end_time: option.end_time,
		end_days: stays ? to.nights : overnight ? 1 : 0,
		minutes: option.minutes,
		notes: [option.note, age].filter(Boolean).join('\n\n'),
		links: option.url ? [{ title: hostOf(option.url), url: option.url }] : [],
		cost_minor: to.cost,
		state: option.state,
		source_ids: quoted ? [known?.id ?? to.sourceId] : []
	});
	return [
		...(quoted && !known ? [{ type: 'add_source' as const, source: { id: to.sourceId, title: hostOf(option.url), url: option.url, notes: '' } }] : []),
		{ type: 'add_item', day_id: to.dayId, item },
		{ type: 'update_option', option_id: option.id, changes: { status: 'favourite', item_id: to.itemId } }
	];
}

/** Reads one stop in each line, such as `Harbour Town 3`. */
export function parseStops(text: string): Option['stops'] {
	return text.split('\n').map((line) => line.trim()).filter(Boolean).map((line) => {
		const match = /^(.*\S)[\s,]+(\d{1,3})$/.exec(line);
		if (!match) throw new Error('Write one stop in each line with its nights, such as “Harbour Town 3”.');
		return { name: match[1]!.replace(/,$/, ''), nights: Number(match[2]) };
	});
}
export const stopsText = (option: Option) => option.stops.map((s) => `${s.name} ${s.nights}`).join('\n');

/** Reads `4 h 20`, `4:20`, `90 min` and `2 h`. */
export function parseDuration(text: string): number | null {
	const value = text.trim();
	if (!value) return null;
	const match = /^(?:(\d{1,4})\s?(?:h|:)\s?)?(?:(\d{1,4})\s?(?:m|min)?)?$/.exec(value);
	if (!match || (!match[1] && !/m/.test(value))) throw new Error('Write a duration such as 4 h 20 min.');
	return Number(match[1] ?? 0) * 60 + Number(match[2] ?? 0);
}

/** One name for each night of a route, in order. The last day has the name of the last stop too. */
export function routeDays(option: Option): string[] {
	const nights = option.stops.flatMap((stop) => Array.from({ length: stop.nights }, () => stop.name));
	return nights.length ? [...nights, option.stops.at(-1)!.name] : [];
}
/** Names the days after the stops and adds the ones that are missing. Items stay on their days. */
export function chooseRoute(plan: Plan, option: Option, newId: () => string): Operation[] {
	const names = routeDays(option);
	const others = plan.shortlist.filter((o) => o.kind === 'route' && o.id !== option.id && o.status === 'favourite');
	return [
		...names.map((title, i): Operation => {
			const day = plan.days[i];
			return day ? { type: 'update_day', day_id: day.id, changes: { title } } : { type: 'add_day', day: { id: newId(), title } };
		}),
		...others.map((o): Operation => ({ type: 'update_option', option_id: o.id, changes: { status: 'idea' } })),
		{ type: 'update_option', option_id: option.id, changes: { status: 'favourite' } }
	];
}
export const nightsOf = (option: Option) => option.stops.reduce((sum, stop) => sum + stop.nights, 0);
/** The note says that the price is for one night, so it is no total. */
export const isPerNight = ({ price_note }: Pick<Option, 'price_note'>) => /(\b(per|a|each|pro|je) |\/ ?)(person (and|und) )?(night|nacht)\b|\bnightly\b/i.test(price_note);
export const isPlanned = (plan: Plan, option: Option) => option.item_id !== null && findItem(plan, option.item_id) !== undefined;

/** The first kind of the shortlist with stays to choose from, and how many wait there. */
export function waitingStays(plan: Plan): { kind: string; count: number } | null {
	for (const { id, own, options } of shortlistKinds(plan)) {
		const count = id === 'stay' || own?.like === 'stay' ? options.filter((o) => o.status !== 'out' && !isPlanned(plan, o)).length : 0;
		if (count) return { kind: id, count };
	}
	return null;
}

/** A price is old after this many days. */
const OLD_AFTER = 30;
export const ageOf = (option: Option, today: string) => {
	const days = option.noted_on ? Math.max(0, daysBetween(option.noted_on, today)) : null;
	return { days, old: days !== null && days > OLD_AFTER };
};

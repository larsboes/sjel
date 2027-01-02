/** What the page works out from a plan. It says so on the page, and it never guesses a travel time. */
import { mainItems } from './apply.js';
import { directionsTo, targetOf } from './maps.js';
import type { Day, Gear, Item, Packed, Place, Plan, State } from './model.js';
import { formatMoney } from './money.js';
import { addDays, daysBetween, formatDuration, localTime, moment, shortDay, zoneName } from './time.js';

export type Span = { start: number; end: number | null };

/** When an item starts and ends. Null when it has no time. A day without a date still has an order. */
export function spanOf(plan: Plan, day: Day, item: Item): Span | null {
	if (!item.time) return null;
	const date = day.date ?? addDays('2001-01-01', plan.days.indexOf(day));
	const zone = item.timezone ?? plan.timezone;
	return {
		start: moment(date, item.time, zone),
		end: item.end_time
			? moment(addDays(date, item.end_days), item.end_time, item.end_timezone ?? zone)
			: null
	};
}

export type Between = { kind: 'free' | 'overlap' | 'order'; text: string };

/** What lies between an item and the timed item before it in the list. Keyed by the ID of the later item. */
export function betweenItems(plan: Plan, day: Day): Map<string, Between> {
	const result = new Map<string, Between>();
	let before = null as { start: number; ends: boolean; until: number } | null;
	for (const item of mainItems(day)) {
		// A stay lasts all night and a note takes no time, so neither blocks another item.
		if (item.kind === 'stay' || item.kind === 'note') continue;
		const span = spanOf(plan, day, item);
		if (!span) {
			// It takes some of the time after the item above, and nobody knows how much.
			if (before) before.ends = false;
			continue;
		}
		if (before) {
			if (span.start < before.start)
				result.set(item.id, { kind: 'order', text: 'Starts before the item above' });
			else if (span.start < before.until)
				result.set(item.id, { kind: 'overlap', text: `Overlaps by ${formatDuration(before.until - span.start)}` });
			// Without an end nobody knows when the item above is over, so the free time is not known either.
			else if (before.ends && span.start > before.until)
				result.set(item.id, { kind: 'free', text: `${formatDuration(span.start - before.until)} between stops` });
		}
		// A longer item before this one can still run when the next one starts.
		before = { start: span.start, ends: span.end !== null, until: Math.max(span.end ?? -Infinity, before?.until ?? -Infinity) };
	}
	return result;
}

/** The items of a day that start before the item above them, or while it still runs. */
export function conflictsOf(plan: Plan, day: Day): Item[] {
	const between = betweenItems(plan, day);
	return mainItems(day).filter(({ id }) => (between.get(id)?.kind ?? 'free') !== 'free');
}

export type Staying = { item: Item; night: number };
/** The stays of the nights before this day, which still hold on it. */
export function continuingStays(plan: Plan, index: number): (Staying & { day: Day })[] {
	return plan.days.slice(0, index).flatMap((day, i) =>
		mainItems(day)
			.filter((item) => item.kind === 'stay' && i + item.end_days >= index)
			.map((item) => ({ item, day, night: index - i + 1 }))
	);
}

/** `Night 2 of 3`, or the check-out on the day after the last night. */
export const nightText = ({ item, night }: Staying) =>
	night > item.end_days ? `Check-out${item.end_time ? ` ${item.end_time}` : ''}` : `Night ${night} of ${item.end_days}`;

/** The stay of the coming night, else the one to leave on this day. */
export function stayOf(plan: Plan, index: number): Staying | undefined {
	const fresh = mainItems(plan.days[index]!).filter((item) => item.kind === 'stay' && item.end_days > 0);
	const all = [...fresh.map((item): Staying => ({ item, night: 1 })), ...continuingStays(plan, index)];
	return all.find(({ item, night }) => night <= item.end_days) ?? all[0];
}

/** The days whose night has no stay and no transport that runs through it. */
function openNights(plan: Plan): Day[] {
	const covered = new Set<number>();
	plan.days.forEach((day, i) => {
		for (const item of mainItems(day)) {
			if (item.kind === 'stay' || item.kind === 'transport')
				for (let night = i; night < i + item.end_days; night++) covered.add(night);
		}
	});
	return plan.days.slice(0, -1).filter((_, i) => !covered.has(i));
}
/** Empty while the plan has no stay at all, because then nobody has started to plan them. */
export const nightsWithoutStay = (plan: Plan): Day[] => (plan.days.some((day) => mainItems(day).some((item) => item.kind === 'stay')) ? openNights(plan) : []);

/** Where the next stay goes: the night that was asked for, else the first open one from today on, with the open nights after it. */
export function stayFits(plan: Plan, today: string, asked?: string): { day: Day; nights: number } | undefined {
	const open = openNights(plan);
	const day = open.find((d) => d.id === asked) ?? open.find((d) => !d.date || d.date >= today) ?? open[0];
	if (!day) return undefined;
	// The last day of the trip has no open night, so there is always an end.
	return { day, nights: plan.days.slice(plan.days.indexOf(day)).findIndex((d) => !open.includes(d)) };
}

export type Total = { currency: string; minor: number; byState: Record<State, number> };
export type Costs = {
	totals: Total[];
	/** Items of the plan without a price. A note needs none. */
	missing: number;
	/** Alternatives, which no total holds. */
	alternatives: number;
};

/** One total for each currency. The app has no exchange rates, so it never adds two currencies. */
export function costsOf(plan: Plan): Costs {
	const totals = new Map<string, Total>();
	let missing = 0;
	let alternatives = 0;
	for (const item of plan.days.flatMap((d) => d.items)) {
		if (item.alternative_to !== null) {
			alternatives++;
			continue;
		}
		if (item.cost_minor === null) {
			if (item.kind !== 'note') missing++;
			continue;
		}
		let total = totals.get(item.currency);
		if (!total) {
			total = {
				currency: item.currency,
				minor: 0,
				byState: { unverified: 0, estimated: 0, quoted: 0, confirmed: 0 }
			};
			totals.set(item.currency, total);
		}
		total.minor += item.cost_minor;
		total.byState[item.state] += item.cost_minor;
	}
	const own = (t: Total) => (t.currency === plan.currency ? 0 : 1);
	return {
		totals: [...totals.values()].sort((a, b) => own(a) - own(b) || a.currency.localeCompare(b.currency)),
		missing,
		alternatives
	};
}

const overlaps = (plan: Plan) =>
	plan.days.reduce(
		(n, day) => n + [...betweenItems(plan, day).values()].filter((b) => b.kind === 'overlap').length,
		0
	);

/** What a change does to the plan, such as `Total +€40` and `1 new overlap`. Empty when it does nothing. */
export function impactOf(before: Plan, after: Plan): string[] {
	const texts: string[] = [];
	const old = new Map(costsOf(before).totals.map((t) => [t.currency, t.minor]));
	const now = new Map(costsOf(after).totals.map((t) => [t.currency, t.minor]));
	for (const currency of new Set([...old.keys(), ...now.keys()])) {
		const by = (now.get(currency) ?? 0) - (old.get(currency) ?? 0);
		if (by) texts.push(`Total ${formatMoney(by, currency, true)}`);
	}
	const count = (by: number, one: string, many: string) => {
		if (by > 0) texts.push(`${by} new ${by === 1 ? one : many}`);
		if (by < 0) texts.push(`${-by} ${by === -1 ? one : many} fewer`);
	};
	count(overlaps(after) - overlaps(before), 'overlap', 'overlaps');
	count(
		nightsWithoutStay(after).length - nightsWithoutStay(before).length,
		'night without a stay',
		'nights without a stay'
	);
	return texts;
}

export type Phase = { state: 'running' | 'upcoming' | 'past' | 'undated'; text: string; day: number };

type Dated = Pick<Plan, 'start' | 'end' | 'timezone'>;

export function phaseOf(trip: Dated, now: number): Phase {
	const { start, end } = trip;
	if (!start || !end) return { state: 'undated', text: 'No dates yet', day: 0 };
	const today = localTime(now, trip.timezone).date;
	if (today > end) return { state: 'past', text: 'Over', day: 0 };
	if (today >= start) {
		const day = daysBetween(start, today) + 1;
		return { state: 'running', text: `Day ${day} of ${daysBetween(start, end) + 1}`, day };
	}
	const days = daysBetween(today, start);
	return { state: 'upcoming', text: days === 1 ? 'Tomorrow' : `In ${days} days`, day: 0 };
}

export type Next = { day: Day; item: Item; start: number | null; running: boolean };

/** The timed item that runs now or comes next. Else the first item of today that has no time. */
export function nextItem(plan: Plan, now: number): Next | null {
	if (!plan.start) return null;
	let best: Next | null = null;
	for (const day of plan.days) {
		if (!day.date) continue;
		for (const item of mainItems(day)) {
			if (item.kind === 'note') continue;
			const span = spanOf(plan, day, item);
			if (!span) continue;
			const running = item.kind !== 'stay' && span.start <= now && span.end !== null && span.end > now;
			if (span.start < now && !running) continue;
			if (!best || span.start < best.start!) best = { day, item, start: span.start, running };
		}
	}
	const today = plan.days.find((d) => d.date === localTime(now, plan.timezone).date);
	if (today && (!best || best.day.date! > today.date!)) {
		const open = mainItems(today).find((i) => !i.time && i.kind !== 'note' && i.kind !== 'stay');
		if (open) return { day: today, item: open, start: null, running: false };
	}
	return best;
}

/** The same next stop on Home and the plan. A journey starts at its origin, not its destination. */
export function nextDetails({ item, day, running }: Next, plan: Plan, places: Record<string, Place>) {
	const from = targetOf(item, places);
	const transport = item.kind === 'transport';
	const to = transport && running ? (item.destination ? { name: item.destination, lat: null, lon: null } : null) : from;
	const startZone = item.timezone ?? plan.timezone;
	const endZone = item.end_timezone ?? startZone;
	const zones = startZone !== endZone || startZone !== plan.timezone;
	const clock = (time: string | null, zone: string) => time && zones ? `${time} ${zoneName(zone)}` : time;
	const arrival = clock(item.end_time, endZone);
	return {
		time: clock(item.time, startZone),
		until: arrival && day.date && item.end_days ? `${shortDay(addDays(day.date, item.end_days))} ${arrival}` : arrival,
		route: transport ? [from?.name, item.destination].filter(Boolean).join(' → ') : '',
		directions: to ? directionsTo(to) : null
	};
}

export function untilText(start: number, now: number): string {
	const ms = start - now;
	if (ms <= 0) return 'Now';
	if (ms < 24 * 3600_000) return `In ${formatDuration(ms)}`;
	const days = Math.round(ms / (24 * 3600_000));
	return `In ${days} ${days === 1 ? 'day' : 'days'}`;
}

/** The trip that the first screen and the offline copy need: the one that runs, else the next one. */
export function pickCurrent<T extends Dated & { status: string }>(trips: T[], now: number): T | undefined {
	const open = trips.filter((t) => t.status !== 'cancelled');
	const running = open.filter((t) => phaseOf(t, now).state === 'running');
	const next = open.filter((t) => phaseOf(t, now).state === 'upcoming');
	return (
		running.sort((a, b) => a.end!.localeCompare(b.end!))[0] ??
		next.sort((a, b) => a.start!.localeCompare(b.start!))[0]
	);
}

/** The time in transport, where the plan knows it. It is a sum, and never an estimate of the app. */
export function travelOf(plan: Plan): { ms: number; missing: number } {
	const sum = { ms: 0, missing: 0 };
	for (const day of plan.days)
		for (const item of mainItems(day)) {
			if (item.kind !== 'transport') continue;
			const span = spanOf(plan, day, item);
			if (span?.end) sum.ms += span.end - span.start;
			else if (item.minutes !== null) sum.ms += item.minutes * 60_000;
			else sum.missing++;
		}
	return sum;
}

export type Weight = { bag: number; worn: number; unknown: number };

/** Only what has a weight counts. `unknown` says how many lines the sum leaves out. */
export function weigh(packing: Packed[], gear: Record<string, Gear>): Weight {
	const sum = { bag: 0, worn: 0, unknown: 0 };
	for (const { item_id, count } of packing) {
		const item = item_id === null ? undefined : gear[item_id];
		if (!item?.weight) sum.unknown++;
		else sum[item.bag === 'wearing' ? 'worn' : 'bag'] += item.weight * count;
	}
	return sum;
}

export const formatWeight = (grams: number) =>
	grams < 1000 ? `${grams} g` : `${(grams / 1000).toLocaleString('en-GB', { maximumFractionDigits: 1 })} kg`;

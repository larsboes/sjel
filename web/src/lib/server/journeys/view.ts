/** Turns the answer of the search service into what the page shows. Every time is German time. */
import { exactly, filled, flag, list, nullable, number, object, optional, ShapeError, text, type Of, type Shape } from '../shape.js';

const ZONE = 'Europe/Berlin';
const clock = new Intl.DateTimeFormat('en-GB', { timeZone: ZONE, hour: '2-digit', minute: '2-digit' });
const date = new Intl.DateTimeFormat('en-GB', { timeZone: ZONE, weekday: 'short', day: 'numeric', month: 'short' });
const isoDate = new Intl.DateTimeFormat('en-CA', { timeZone: ZONE, dateStyle: 'short' });

const instant: Shape<number> = (value, path) => {
	const time = Date.parse(filled(value, path));
	if (Number.isNaN(time)) throw new ShapeError(`${path} is not a time.`);
	return time;
};

const leg = object({
	origin: text,
	destination: text,
	origin_ref: nullable(text),
	destination_ref: nullable(text),
	departure: instant,
	arrival: instant,
	planned_departure: nullable(instant),
	planned_arrival: nullable(instant),
	line_name: text,
	walking: flag,
	cancelled: flag
});
const journey = object({
	departure: instant,
	arrival: instant,
	price_eur: nullable(number),
	fare_name: optional(nullable(text), null),
	booking_url: optional(nullable(text), null),
	arrival_margin_minutes: optional(nullable(number), null),
	budget_status: optional(nullable(text), null),
	ticket_issuers: list(filled),
	transfer_risks: optional(list(object({ status: text })), []),
	legs: list(leg)
});
const station = object({ id: text, name: filled });
const payload = object({
	schema_version: exactly(1),
	observed_at: instant,
	boarding_minutes: number,
	min_margin_minutes: optional(nullable(number), null),
	origin: station,
	destination: station,
	journeys: list(journey),
	recommended_index: nullable(number),
	arrive_by: optional(nullable(instant), null),
	when: optional(nullable(instant), null),
	max_eur: optional(nullable(number), null),
	backup: nullable(object({ from: filled, journey })),
	backup_checked: flag
});
type Journey = Of<typeof journey>;
type Leg = Of<typeof leg>;

/** `planned` is set when the train runs at another time than planned. */
export type Time = { clock: string; day: string; planned?: string };
export type Part =
	| { kind: 'ride'; line: string; from: string; to: string; dep: Time; arr: Time; minutes: number }
	/** `walkTo` is the other station of the change. `short` is less time than the boarding allowance. */
	| { kind: 'change'; at: string; minutes: number; walkTo?: string; short: boolean }
	/** A walk before the first train or after the last one. */
	| { kind: 'walk'; from: string; to: string; minutes: number };
export type Option = {
	/** The departure in milliseconds, to tell when the train has left. */
	leaves: number;
	dep: Time;
	arr: Time;
	/** Calendar days between departure and arrival. */
	nights: number;
	minutes: number;
	changes: number;
	short: boolean;
	parts: Part[];
	price: number | null;
	fare: string | null;
	budget: 'within_budget' | 'over_budget' | 'unpriced' | null;
	/** Minutes before the deadline. A late backup has a negative number. */
	margin: number | null;
	/** Who issues the tickets. More than one means separate tickets. */
	issuers: string[];
	book: { href: string; host: string } | null;
};
/** `atStart`: it replaces the whole journey, not only the part after a change. */
export type Backup = { from: string; atStart: boolean; option: Option };
export type Result = {
	observed: number;
	from: { id: string; name: string };
	to: { id: string; name: string };
	arriveBy: Time | null;
	leaveAt: Time | null;
	maxEur: number | null;
	/** Set when the recommended train arrives closer to the deadline than this many minutes. */
	smallMargin: number | null;
	recommended: Option | null;
	others: Option[];
	backup: Backup | null;
	/** False when the lookup failed, so nothing is known about a backup. */
	backupChecked: boolean;
};

function time(at: number, planned: number | null = null): Time {
	const shown = { clock: clock.format(at), day: date.format(at) };
	return planned === null || planned === at ? shown : { ...shown, planned: clock.format(planned) };
}
const minutes = (from: number, to: number) => Math.round((to - from) / 60_000);
const dayNumber = (at: number) => Date.parse(isoDate.format(at)) / 86_400_000;

function bookingLink(url: string | null): Option['book'] {
	if (!url || !URL.canParse(url)) return null;
	const { protocol, hostname, href } = new URL(url);
	return protocol === 'https:' ? { href, host: hostname.replace(/^www\./, '') } : null;
}

function readParts({ legs, transfer_risks }: Journey, boarding: number): Part[] {
	const parts: Part[] = [];
	const walk = (walks: Leg[]) => {
		const [first, last] = [walks[0], walks.at(-1)];
		if (first && last && last.arrival > first.departure)
			parts.push({ kind: 'walk', from: first.origin, to: last.destination, minutes: minutes(first.departure, last.arrival) });
	};
	let walks: Leg[] = [];
	let previous: Leg | undefined;
	let rides = 0;
	for (const next of legs) {
		if (next.walking) {
			walks.push(next);
			continue;
		}
		const last = parts.at(-1);
		if (previous && last?.kind === 'ride' && transfer_risks[rides - 1]?.status === 'same_train') {
			last.to = next.destination;
			last.arr = time(next.arrival, next.planned_arrival);
			last.minutes += minutes(previous.arrival, next.arrival);
		} else {
			if (previous) {
				const gap = minutes(previous.arrival, next.departure);
				const same = previous.destination_ref
					? previous.destination_ref === next.origin_ref
					: previous.destination === next.origin;
				parts.push({
					kind: 'change',
					at: previous.destination,
					minutes: gap,
					short: gap < boarding,
					...(!same && { walkTo: next.origin })
				});
			} else walk(walks);
			parts.push({
				kind: 'ride',
				line: next.line_name || 'Train',
				from: next.origin,
				to: next.destination,
				dep: time(next.departure, next.planned_departure),
				arr: time(next.arrival, next.planned_arrival),
				minutes: minutes(next.departure, next.arrival)
			});
		}
		rides++;
		previous = next;
		walks = [];
	}
	walk(walks);
	return parts;
}

function readOption(found: Journey, boarding: number): Option {
	const { departure, arrival, legs, budget_status: budget } = found;
	const parts = readParts(found, boarding);
	const changes = parts.filter((part) => part.kind === 'change');
	return {
		leaves: departure,
		dep: time(departure, legs[0]?.planned_departure),
		arr: time(arrival, legs.at(-1)?.planned_arrival),
		nights: dayNumber(arrival) - dayNumber(departure),
		minutes: minutes(departure, arrival),
		changes: changes.length,
		short: changes.some((change) => change.short),
		parts,
		price: found.price_eur,
		fare: found.price_eur === null ? null : found.fare_name,
		budget: budget === 'within_budget' || budget === 'over_budget' || budget === 'unpriced' ? budget : null,
		margin: found.arrival_margin_minutes,
		issuers: found.ticket_issuers,
		book: bookingLink(found.booking_url)
	};
}

export const readSearch: Shape<Result> = (value, path) => {
	const found = payload(value, path);
	const option = (one: Journey) => readOption(one, found.boarding_minutes);
	const recommended = found.recommended_index === null ? undefined : found.journeys[found.recommended_index];
	const [margin, enough] = [recommended?.arrival_margin_minutes ?? null, found.min_margin_minutes];
	const others = found.journeys.filter((one) => one !== recommended);
	return {
		observed: found.observed_at,
		from: found.origin,
		to: found.destination,
		arriveBy: found.arrive_by === null ? null : time(found.arrive_by),
		leaveAt: found.when === null ? null : time(found.when),
		maxEur: found.max_eur,
		smallMargin: margin !== null && enough !== null && margin < enough ? enough : null,
		recommended: recommended ? option(recommended) : null,
		others: others.sort((a, b) => a.departure - b.departure || a.arrival - b.arrival).map(option),
		backup: found.backup && {
			from: found.backup.from,
			atStart: found.backup.from === found.origin.name,
			option: {
				...option(found.backup.journey),
				margin: found.arrive_by === null ? null : minutes(found.backup.journey.arrival, found.arrive_by)
			}
		},
		backupChecked: found.backup_checked
	};
};

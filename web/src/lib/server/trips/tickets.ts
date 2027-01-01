/**
 * Tickets that the iPhone read.
 *
 * A ticket can come late and more than once, because the phone keeps it until the server answers. So it names no revision: it only adds
 * a journey or fills what the plan does not know, and the same ticket again changes nothing. The owner undoes it like any other change.
 */
import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { addDays, daysBetween, localTime } from '#lib/trips/time.js';
import { blankItem, type BookingTrip, type Day, type Item, type ItemChanges, type Operation, type Plan } from '#lib/trips/model.js';
import { bookingTrips, changeTrip, createTrip, previewChange, readTrip } from './service.js';
import type { Ticket, TicketLeg } from './shapes.js';

export type TicketAnswer = {
	trip_id: string;
	title: string;
	/** False when the trip already had every journey, date and source. */
	changed: boolean;
	/** `item_id` is null when the owner removed the journey since. `other_times` says that the plan keeps times that the ticket does not have. */
	legs: { id: string; item_id: string | null; other_times: boolean }[];
};

/** The number of a train or a flight in a title, such as "ZZ101" in "Flight ZZ 101". `LegMode.code` in SjelKit reads it the same way. */
const codeIn = (title: string) => /\b([A-Z]{1,4}|[A-Z][0-9]|[0-9][A-Z]) ?\d{1,5}\b/.exec(title)?.[0].replace(' ', '') ?? null;

type Times = Pick<Item, 'time' | 'end_time' | 'end_days' | 'timezone' | 'end_timezone'> & { date: string };

/** What the clocks at both ends show. The ticket has only the distance to UTC, so the zone is the one of the trip or of the phone when that fits. */
function timesOf(leg: TicketLeg, trip: string, phone: string): Times {
	const clock = (text: string) => {
		const at = Date.parse(text), [date, time] = [text.slice(0, 10), text.slice(11, 16)];
		const fits = [trip, phone].find((zone) => {
			const local = localTime(at, zone);
			return local.date === date && local.time === time;
		});
		if (fits) return { date, time, zone: fits };
		const hours = /[+-]\d\d:00$/.test(text) ? Number(text.slice(-6, -3)) : text.endsWith('Z') ? 0 : null;
		// Such a zone counts the other way round: "Etc/GMT-9" is nine hours ahead of UTC.
		const zone = hours === null ? trip : hours === 0 ? 'Etc/GMT' : `Etc/GMT${hours > 0 ? '-' : '+'}${Math.abs(hours)}`;
		return { ...localTime(at, zone), zone };
	};
	const from = clock(leg.departs), to = clock(leg.arrives);
	return {
		date: from.date, time: from.time, end_time: to.time, end_days: daysBetween(from.date, to.date),
		timezone: from.zone === trip ? null : from.zone, end_timezone: to.zone === from.zone ? null : to.zone
	};
}

/** The same number on the same day, or without a number the same minute. */
function sameJourney(day: Day | undefined, leg: TicketLeg, time: string | null): Item | undefined {
	const code = codeIn(leg.title);
	return day?.items.find((item) => item.kind === 'transport' && item.alternative_to === null && (code ? codeIn(item.title) === code : item.time !== null && item.time === time));
}
const dayOn = (plan: Plan, date: string) => plan.days.find((day) => day.date === date);
const legDates = ({ date, end_days }: Times) => [date, addDays(date, end_days)];

export function takeTicket(db: Database, ticket: Ticket): TicketAnswer {
	return db.transaction(() => {
		const earlier = db.query<{ trip_id: string }, [string]>('select trip_id from trip_plans where change_id = ? limit 1').get(ticket.id);
		if (earlier) return answerFor(db, earlier.trip_id, ticket, false);

		const open = bookingTrips(db);
		const datesIn = (zone: string) => ticket.legs.flatMap((leg) => legDates(timesOf(leg, zone, ticket.timezone)));
		const holding = open.find((trip) => {
			const { plan } = readTrip(db, trip.id);
			return ticket.legs.some((leg) => {
				const { date, time } = timesOf(leg, trip.timezone, ticket.timezone);
				return sameJourney(dayOn(plan, date), leg, time);
			});
		});
		const days = (trip: BookingTrip) => daysBetween(trip.start, trip.end);
		const fitting = open.filter((trip) => datesIn(trip.timezone).every((date) => trip.start <= date && date <= trip.end)).sort((a, b) => days(a) - days(b) || a.start.localeCompare(b.start))[0];

		if (ticket.trip === 'new' || (ticket.trip === 'auto' && !holding && !fitting)) {
			if (holding) throw new RequestError(422, 'This journey is already in another trip.');
			const dates = datesIn(ticket.timezone).sort();
			const id = createTrip(db, { title: ticket.title, start: dates[0]!, end: dates.at(-1)!, timezone: ticket.timezone, currency: ticket.currency });
			return add(db, id, ticket);
		}
		if (ticket.trip === 'auto') return add(db, (holding ?? fitting)!.id, ticket);
		if (holding && holding.id !== ticket.trip) throw new RequestError(422, 'This journey is already in another trip.');
		if (!open.some(({ id }) => id === ticket.trip)) throw new RequestError(422, 'This trip takes no booking any more.');
		return add(db, ticket.trip, ticket);
	}).immediate();
}

function add(db: Database, id: string, ticket: Ticket): TicketAnswer {
	const { plan: old, revision } = readTrip(db, id);
	const legs = ticket.legs.map((leg) => ({ leg, ...timesOf(leg, old.timezone, ticket.timezone) }));
	const dates = [old.start!, old.end!, ...legs.flatMap(legDates)].sort();
	const operations: Operation[] = [];
	// The owner chose this trip, so it grows by the days of the ticket.
	if (dates[0] !== old.start || dates.at(-1) !== old.end) operations.push({ type: 'set_dates', start: dates[0]!, end: dates.at(-1)!, move_days: false });
	const plan = operations.length ? previewChange(db, id, { base_revision: revision, summary: '', operations }) : old;

	const existing = plan.sources.find((s) => ticket.file && !s.url && s.notes === ticket.file);
	const source = existing?.id ?? `ticket-${ticket.id}`, writes: Operation[] = [];
	for (const { leg, date, ...times } of legs) {
		const day = dayOn(plan, date);
		if (!day) throw new RequestError(422, 'This trip has no day on the date of the ticket.');
		const known = sameJourney(day, leg, times.time);
		if (known) {
			const changes = missing(known, leg, times);
			if ((ticket.file || Object.keys(changes).length) && !known.source_ids.includes(source)) changes.source_ids = [...known.source_ids, source];
			if (Object.keys(changes).length) writes.push({ type: 'update_item', item_id: known.id, changes });
		} else {
			const fields: ItemChanges = { kind: 'transport', title: leg.title, location: leg.from, destination: leg.to, ...times, booking: leg.booking, notes: leg.notes, state: 'confirmed', source_ids: [source] };
			writes.push({ type: 'add_item', day_id: day.id, item: blankItem(leg.id, plan, fields) });
		}
	}
	if (!writes.length && !operations.length) return answerFor(db, id, ticket, false);
	if (writes.length && !existing) operations.push({ type: 'add_source', source: { id: source, title: `Ticket ${codeIn(ticket.legs[0]!.title) ?? ''}`.trim(), url: '', notes: ticket.file } });
	operations.push(...writes);
	const [first] = ticket.legs, more = ticket.legs.length - 1;
	changeTrip(db, id, { base_revision: revision, summary: `Ticket ${first!.title}${more ? ` and ${more} more` : ''}`.slice(0, 200), operations, change_id: ticket.id });
	return answerFor(db, id, ticket, true);
}

/** Only what the plan does not know. What the owner wrote stays. */
function missing(item: Item, leg: TicketLeg, times: Omit<Times, 'date'>): ItemChanges {
	const changes: ItemChanges = {};
	if (item.time === null && item.end_time === null) Object.assign(changes, times);
	if (!item.booking && leg.booking) changes.booking = leg.booking;
	if (!item.location && item.place_id === null) changes.location = leg.from;
	if (!item.destination) changes.destination = leg.to;
	if (!item.notes && leg.notes) changes.notes = leg.notes;
	if (item.state !== 'confirmed') changes.state = 'confirmed';
	return changes;
}

function answerFor(db: Database, id: string, ticket: Ticket, changed: boolean): TicketAnswer {
	const { plan } = readTrip(db, id), items = plan.days.flatMap((day) => day.items);
	return {
		trip_id: id, title: plan.title, changed,
		legs: ticket.legs.map((leg) => {
			const { date, ...times } = timesOf(leg, plan.timezone, ticket.timezone);
			const item = items.find((i) => i.id === leg.id) ?? sameJourney(dayOn(plan, date), leg, times.time);
			return { id: leg.id, item_id: item?.id ?? null, other_times: !!item && (item.time !== times.time || item.end_time !== times.end_time) };
		})
	};
}

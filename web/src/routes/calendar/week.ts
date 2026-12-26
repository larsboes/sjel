import { ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';
import type { Shown } from './selection.js';

export const DAY = 24 * 60;
/** A shorter event is drawn this long, so its title has room. */
const SHORTEST = 30;

export type Block = { event: Shown; from: number; until: number; lane: number; lanes: number };

/** The minutes since midnight in Berlin. An event from the day before starts at 0, and one into the next day ends at 24:00. */
export function minutes(time: number, date: string): number {
	const local = localTime(time, ZONE);
	if (local.date !== date) return local.date < date ? 0 : DAY;
	const [hour, minute] = local.time.split(':').map(Number);
	return hour! * 60 + minute!;
}

/** Puts the events of one day beside each other where they overlap. */
export function blocks(events: Shown[], date: string): Block[] {
	const timed = events
		.filter((event) => !event.allDay)
		.map((event): Block => {
			const from = Math.min(minutes(event.from, date), DAY - SHORTEST);
			return { event, from, until: Math.max(minutes(event.until, date), from + SHORTEST), lane: 0, lanes: 1 };
		})
		.sort((a, b) => a.from - b.from || b.until - a.until);
	let group: Block[] = [];
	let ends: number[] = [];
	const close = () => {
		for (const block of group) block.lanes = ends.length;
		group = [];
		ends = [];
	};
	for (const block of timed) {
		if (ends.every((end) => end <= block.from)) close();
		const free = ends.findIndex((end) => end <= block.from);
		block.lane = free < 0 ? ends.length : free;
		ends[block.lane] = block.until;
		group.push(block);
	}
	close();
	return timed;
}

/** The full hours that the week shows: the working day, and more when an event needs it. */
export function hoursOf(all: Block[]): { first: number; last: number } {
	return {
		first: Math.min(8, ...all.map(({ from }) => Math.floor(from / 60))),
		last: Math.max(20, ...all.map(({ until }) => Math.ceil(until / 60)))
	};
}

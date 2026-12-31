import { parseTime, ZONE } from '#lib/overview-time.js';
import { addDays, localTime } from '#lib/trips/time.js';
import type { Snapshot } from './schemas.js';

export const DAYS = 30;

/** `unknown`: before the first backup, or after the last time that the Mac looked. It never counts as missed. */
export type BackupDay = { date: string; state: 'saved' | 'missed' | 'unknown' };
export type BackupRow = { name: string; last: number | null; days: BackupDay[]; saved: number; missed: string[] };

const dayOf = (at: number) => localTime(at, ZONE).date;

/** The last days of each backup, the oldest first. `live` is the marker of the node, which is newer than the copy on the Mac. */
export function backupDays(found: Snapshot<'backups'>['backups'], now: number, live: { name: string; stamp: number | null }[] = []): BackupRow[] {
	const today = dayOf(now);
	const dates = Array.from({ length: DAYS }, (_, i) => addDays(today, i + 1 - DAYS));
	return found.map(({ name, since, checked, runs }) => {
		const marker = live.find((mark) => mark.name === name)?.stamp ?? null;
		const times = [...runs.map(parseTime), marker].filter((at) => at !== null && at <= now) as number[];
		const saved = new Set(times.map(dayOf));
		const [first, seen] = [parseTime(since), parseTime(checked)];
		const days = dates.map((date): BackupDay => {
			if (saved.has(date)) return { date, state: 'saved' };
			// The day of the last look is not over yet, so its backup can still come.
			const known = first !== null && seen !== null && date > dayOf(first) && date < dayOf(Math.min(seen, now));
			return { date, state: known ? 'missed' : 'unknown' };
		});
		return {
			name, days,
			last: times.length ? Math.max(...times) : null,
			saved: days.filter(({ state }) => state === 'saved').length,
			missed: days.filter(({ state }) => state === 'missed').map(({ date }) => date)
		};
	});
}

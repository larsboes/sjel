import { backupDays } from '#lib/server/overview/backups.js';
import { health } from '#lib/server/overview/health.js';
import { getApp } from '#lib/server/app.js';
import { nextOfFocus } from '#lib/server/life/views.js';
import { loadAll, security } from '#lib/server/overview/views.js';
import { priorities, recordTasks } from '#lib/server/overview/tasks.js';
import { currentTrip, listTrips } from '#lib/server/trips/service.js';

/** Null when the trips cannot be read. Then Home says so, and the rest of it still works. */
function readTrips(now: number) {
	const { db } = getApp();
	try {
		const all = listTrips(db);
		return { current: currentTrip(db, now, all), newer: all.some((trip) => trip.newer) };
	} catch {
		// Without the error, because it can hold content of a trip.
		console.error('Cannot read the trips for Home.');
		return null;
	}
}

/** Null without a goal in focus that has an open step. A goal that cannot be read never stops Home. */
function readGoal() {
	try {
		return nextOfFocus(getApp().db);
	} catch {
		console.error('Cannot read the goals for Home.');
		return null;
	}
}

export async function load() {
	const all = loadAll(getApp().snapshots, recordTasks(getApp().db));
	const found = all.decisions && security(all.decisions);
	const now = Date.now();
	const backups = getApp().snapshots.get('backups');
	const node = health();
	return {
		now,
		trips: readTrips(now),
		goal: readGoal(),
		tasks: all.tasks ? priorities(all.tasks.tasks, now) : null,
		taskAge: all.freshness('tasks'),
		health: node,
		backups: backups.state === 'ok' ? backupDays(backups.data.backups, now, [{ name: 'Web app', stamp: node?.backups[0]?.stamp ?? null }]) : [],
		nightly: all.nightly && { failed: all.nightly.failed, age: all.freshness('nightly') },
		security: found && {
			items: found.items,
			fixes: found.fixes,
			automatic: found.automatic,
			waiting: found.waiting.length,
			gap: found.gap
		},
		data: [all.freshness('decisions'), all.freshness('stack'), all.freshness('stars')]
	};
}

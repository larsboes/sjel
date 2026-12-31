import { getApp } from '#lib/server/app.js';
import { areasOf, goalsOf, pinsOf, unanswered, yearsAt } from '#lib/server/life/views.js';
import { reviewedAt } from '#lib/server/life/week.js';

export function load({ locals }) {
	const { db } = getApp();
	const pins = pinsOf(db);
	const goals = goalsOf(db, pins);
	const years = yearsAt(Date.now());
	return { goals, areas: areasOf(goals, pins), pins: pins.length, years, waiting: unanswered(goals, years).length, reviewed: reviewedAt(db, locals.login) };
}

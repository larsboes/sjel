import { getApp } from '#lib/server/app.js';
import { areasOf, goalsOf, pinsOf, unanswered, yearsAt } from '#lib/server/life/views.js';

export function load() {
	const { db } = getApp();
	const pins = pinsOf(db);
	const goals = goalsOf(db, pins);
	const years = yearsAt(Date.now());
	return { goals, areas: areasOf(goals, pins), pins: pins.length, years, waiting: unanswered(goals, years).length };
}

import { getApp } from '#lib/server/app.js';
import { goalsOf, unanswered, yearsAt } from '#lib/server/life/views.js';
import { historyOf } from '#lib/server/records/history.js';

export function load() {
	const { db } = getApp();
	const years = yearsAt(Date.now());
	return { goals: unanswered(goalsOf(db), years), years, activity: historyOf(db, { limit: 20 }) };
}

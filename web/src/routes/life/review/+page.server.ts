import { getApp } from '#lib/server/app.js';
import { goalsOf, unanswered, yearsAt } from '#lib/server/life/views.js';

export function load() {
	const years = yearsAt(Date.now());
	return { goals: unanswered(goalsOf(getApp().db), years), years };
}

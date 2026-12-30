import { getApp } from '#lib/server/app.js';
import { areasOf, goalsOf, pinsOf, yearsAt } from '#lib/server/life/views.js';

export function load() {
	const { db } = getApp();
	const pins = pinsOf(db);
	const goals = goalsOf(db, pins);
	return {
		pins, areas: areasOf(goals, pins).map(({ name }) => name), years: yearsAt(Date.now()),
		goals: goals.filter((g) => g.status === 'open').map(({ id, name, revision, pinIds, cover, steps, by, target }) =>
			({ id, name, revision, pinIds, cover, next: steps.find((step) => !step.done)?.name, by, hasTarget: target !== null }))
	};
}

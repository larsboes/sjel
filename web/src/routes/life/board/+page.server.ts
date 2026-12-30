import { getApp } from '#lib/server/app.js';
import { areasOf, goalsOf, pinsOf, yearsAt } from '#lib/server/life/views.js';

export function load() {
	const { db } = getApp();
	const pins = pinsOf(db);
	return { pins, areas: areasOf(goalsOf(db, pins), pins).map(({ name }) => name), years: yearsAt(Date.now()) };
}

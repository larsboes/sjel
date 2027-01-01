import { getApp } from '#lib/server/app.js';
import { readAllShared } from '#lib/server/records/store.js';
import { readHours } from '#lib/hours.js';
import { review } from '#lib/server/life/cards.js';

export function load({ locals }) {
	const { db, snapshots } = getApp();
	const { made, cards, review: { revision, canUndo } } = review(db, snapshots, locals.login);
	return { made, cards, revision, canUndo, hours: readHours(readAllShared(db, 'hours')) };
}

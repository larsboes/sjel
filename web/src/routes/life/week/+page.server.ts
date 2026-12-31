import { getApp } from '#lib/server/app.js';
import { review } from '#lib/server/life/cards.js';

export function load({ locals }) {
	const { db, snapshots } = getApp();
	const { made, cards, review: { revision, canUndo } } = review(db, snapshots, locals.login);
	return { made, cards, revision, canUndo };
}

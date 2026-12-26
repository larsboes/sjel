import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { listLayouts, readLayout, readPlan, thingsToTry } from '#lib/server/rooms/store.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params: { flat, stamp }, url }) => {
	const { db } = getApp();
	const plan = readPlan(db, flat, stamp);
	if (!plan) error(404, 'This scan does not exist.');
	const id = url.searchParams.get('layout');
	const layout = id ? readLayout(db, plan, flat, stamp, id) : null;
	if (id && !layout) error(404, 'This layout does not exist.');
	return { flat, stamp, plan, layout, layouts: listLayouts(db, flat, stamp), things: thingsToTry(db) };
};

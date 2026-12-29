import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { listLayouts, readLayout, readRoom, thingsToTry } from '#lib/server/rooms/store.js';
import { splatOf } from '#lib/server/rooms/splats.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params: { flat, stamp }, url }) => {
	const { db } = getApp();
	const room = readRoom(db, flat, stamp);
	if (!room) error(404, 'This scan does not exist.');
	const { plan, space } = room;
	const id = url.searchParams.get('layout');
	const layout = id ? readLayout(db, plan, flat, stamp, id) : null;
	if (id && !layout) error(404, 'This layout does not exist.');
	return { trial: url.searchParams.get('try'), flat, stamp, plan, space, splat: splatOf(db, flat, stamp), layout, layouts: listLayouts(db, flat, stamp), things: thingsToTry(db) };
};

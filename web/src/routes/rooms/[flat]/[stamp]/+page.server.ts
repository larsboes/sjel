import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { gearInRoom, listLayouts, readLayout, readRoom, tasksInRoom, thingsToTry } from '#lib/server/rooms/store.js';
import { splatOf } from '#lib/server/rooms/splats.js';
import { SCAN } from '../../compare.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params: { flat, stamp }, url }) => {
	const { db } = getApp();
	const room = readRoom(db, flat, stamp);
	if (!room) error(404, 'This scan does not exist.');
	const { plan, space } = room;
	const id = url.searchParams.get('layout');
	const layout = id ? readLayout(db, plan, flat, stamp, id) : null;
	if (id && !layout) error(404, 'This layout does not exist.');
	const second = url.searchParams.get('with');
	const beside = second === 'scan' ? { id: '', name: SCAN, pieces: plan.pieces } : second ? readLayout(db, plan, flat, stamp, second) : null;
	if (second && !beside) error(404, 'This layout does not exist.');
	const gear = gearInRoom(db, flat, stamp);
	return { beside, trial: url.searchParams.get('try'), flat, stamp, plan, space, splat: splatOf(db, flat, stamp), layout, layouts: listLayouts(db, flat, stamp), things: thingsToTry(db), gear, roomTasks: tasksInRoom(db, flat, gear) };
};

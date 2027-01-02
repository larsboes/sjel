import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { goalPage, yearsAt } from '#lib/server/life/views.js';
import { openProjects } from '#lib/server/projects/all.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	const notes = snapshots.get('notes');
	const found = goalPage(db, openProjects(db, notes.state === 'ok' ? notes.data.notes : []), params.id);
	if (!found) error(404, 'This goal does not exist.');
	return {
		...found,
		years: yearsAt(Date.now()),
		ontology: recordContext(db, snapshots, `goal:${params.id}`, { recordKind: 'goals', recordId: params.id })
	};
};

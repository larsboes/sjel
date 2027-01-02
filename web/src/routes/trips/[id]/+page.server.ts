import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { RequestError } from '#lib/server/body.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { mapSettings } from '#lib/server/settings/map.js';
import { readOriginal, readTrip } from '#lib/server/trips/service.js';
import { preparation, storedAt } from '#lib/server/trips/preparation.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, snapshots } = getApp();
	try {
		const view = readTrip(db, params.id);
		return {
			view,
			prep: preparation(db, params.id, view.plan),
			stored: storedAt(db, view),
			original: readOriginal(db, params.id),
			now: Date.now(),
			map: mapSettings(db) !== null,
			ontology: recordContext(db, snapshots, `trip:${params.id}`, { recordKind: 'trip', recordId: params.id })
		};
	} catch (problem) {
		if (problem instanceof RequestError) error(problem.status, problem.message);
		throw problem;
	}
};

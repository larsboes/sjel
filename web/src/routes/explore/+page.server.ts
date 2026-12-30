import { getApp } from '#lib/server/app.js';
import { life, technology } from '#lib/server/explore/data.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ url }) => {
	const { db, snapshots } = getApp();
	const tools = url.searchParams.get('tools') === '1';
	const dataset = tools ? technology(snapshots) : life(db, snapshots);
	const at = url.searchParams.get('at') ?? '';
	return {
		tools, dataset, at: dataset.nodes.some(n => n.id === at) ? at : '',
		version: tools && at.startsWith('package:') ? url.searchParams.get('version') : null,
		map: !tools && url.searchParams.get('view') === 'map'
	};
};

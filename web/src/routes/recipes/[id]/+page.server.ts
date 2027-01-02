import { loadRecord } from '#lib/server/records/load.js';
import { recipeSources } from '#lib/server/records/pages.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const data = loadRecord('recipes', params.id);
	return { ...data, links: [...data.links, ...recipeSources(data.record.text)] };
};

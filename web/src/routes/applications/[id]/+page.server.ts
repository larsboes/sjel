import { loadRecord } from '#lib/server/records/load.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => loadRecord('applications', params.id);

import { getApp } from '#lib/server/app.js';
import { freshness } from '#lib/server/overview/views.js';
import { studioPage } from '#lib/server/studio.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = () => {
	const found = getApp().snapshots.get('studio');
	return { studio: found.state === 'ok' ? studioPage(found.data) : null, age: freshness('studio', found, Date.now()) };
};

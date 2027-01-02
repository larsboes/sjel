import { getApp } from '#lib/server/app.js';
import { waitingEntries } from '#lib/server/journal/edits.js';
import { find, recentDays, shelves } from '#lib/server/journal/views.js';
import { freshness } from '#lib/server/overview/views.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ url }) => {
	const { db, snapshots } = getApp();
	const found = snapshots.get('journal');
	const journal = found.state === 'ok' ? found.data : { vault: '', root: '', notes: [] };
	const query = url.searchParams.get('q')?.trim() ?? '';
	return {
		query,
		found: query ? find(journal, query) : null,
		days: recentDays(journal, waitingEntries(db), db),
		shelves: shelves(journal),
		count: journal.notes.length,
		age: freshness('journal', found, Date.now())
	};
};

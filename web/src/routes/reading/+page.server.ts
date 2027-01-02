import { getApp } from '#lib/server/app.js';
import { decisions } from '#lib/server/explore/changes.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { loadAll } from '#lib/server/overview/views.js';
import { isLoose, readingGroup } from '#lib/reading.js';
import { readingCatalog, type ReadingComparison } from '#lib/server/reading/compare.js';
import { metadata, privateKeys } from '#lib/server/reading/metadata.js';
import { readingRows } from '#lib/server/records/reading.js';
import { formatAge } from '#lib/overview-time.js';
import type { PageServerLoad } from './$types.js';

const UNCOMPARED: ReadingComparison = { known: null, alternatives: [], trial: '', differences: [], area: '', stackAt: '', starsAt: '' };

export const load: PageServerLoad = ({ url }) => {
	const { db, snapshots } = getApp();
	const sources = loadAll(snapshots);
	const catalog = readingCatalog(sources);
	const targets = new Map(catalog.options.map((o) => [o.node, o]));
	const cache = metadata(db);
	const blocked = privateKeys(sources.stars);
	const links = Map.groupBy(decisions(db, false).filter((e) => e.relation === 'about'), (e) => e.from);
	const at = url.searchParams.get('at');
	const against = url.searchParams.get('against') ?? '';
	const now = Date.now();
	const entries = readingRows(db).map((record) => {
		const { id, fields } = record;
		const meta = cache.get(fields.key);
		const edits = (links.get('reading:' + id) ?? []).map((e) => ({ ...e, name: targets.get(e.to)?.name ?? e.to }));
		const connected = edits.filter((e) => e.active).map((e) => targets.get(e.to)).filter((t) => !!t);
		const rejected = new Set(edits.filter((e) => !e.active).map((e) => e.to));
		const group = readingGroup(fields);
		const loose = isLoose(fields) && !connected.length;
		const result = loose ? UNCOMPARED : catalog.compare(record, meta?.info, id === at ? against : '', rejected);
		const best = result.known || result.alternatives[0];
		const feed = fields.captures.every((c) => c.source === 'Feed');
		return {
			record, group, loose, host: new URL(fields.url).hostname, feed, edits, age: formatAge(Date.parse(fields.saved_at), now),
			match: connected.map((t) => t.name).join(', ') || best?.name || '', area: connected[0]?.area || result.area,
			connected: connected.length > 0, known: !!result.known, comparison: result,
			privateRepo: blocked.has(fields.key), info: meta?.info, pending: !!meta?.request, failed: !!meta?.failed
		};
	}).sort((a, b) => Number(a.feed) - Number(b.feed) || b.record.fields.saved_at.localeCompare(a.record.fields.saved_at)
		// A list of bookmarks has one day, and its headings are the reasons.
		|| a.record.fields.reason.localeCompare(b.record.fields.reason) || a.record.name.localeCompare(b.record.name));
	const ontology =
		at && entries.some((e) => e.record.id === at && !e.loose)
			? recordContext(db, snapshots, `reading:${at}`, { recordKind: 'reading', recordId: at })
			: null;
	return { entries, options: catalog.options, ages: [sources.freshness('stack'), sources.freshness('stars')], at, against, ontology };
};

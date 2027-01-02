import { redirect } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { bridge } from '#lib/server/explore/bridge.js';
import { mapHref } from '#lib/explore/map/view.js';
import { life, technology } from '#lib/server/explore/data.js';
import { offered } from '#lib/server/records/model.js';
import { ARRANGEMENTS } from '#lib/explore/arrange.js';
import { COOKIE, readChoice } from '#lib/explore/memory.js';
import type { Scope } from '#lib/explore/ontology.js';
import type { PageServerLoad } from './$types.js';

/** `?tools=1` is the address of the technology from before both graphs were one. */
const scopes: Record<string, Scope> = { life: 'Life', technology: 'Technology', all: 'All' };
export const load: PageServerLoad = ({ url, cookies }) => {
	const { db, snapshots } = getApp();
	const asked = url.searchParams.get('at') ?? '';
	// `?by=area` or `?by=folder` is the technology view: every tool, arranged by its area or by the folders of the projects.
	const by = ARRANGEMENTS.find((one) => one !== 'kind' && one === url.searchParams.get('by')) ?? 'kind';
	const dataset = life(db, snapshots);
	const inventory = technology(snapshots, { every: by !== 'kind', keep: asked, db });
	const both = bridge(dataset, inventory, snapshots, db);
	const at = both.same[asked] ?? asked;
	const has = (nodes: { id: string }[]) => nodes.some((n) => n.id === at);
	// An address with a record or a choice says what it wants. The device remembers the rest.
	const last = asked ? undefined : readChoice(cookies.get(COOKIE));
	const wanted = scopes[url.searchParams.get('scope') ?? ''] ?? (by !== 'kind' || url.searchParams.get('tools') === '1' ? 'Technology' : (last?.scope ?? 'Life'));
	const inLife = has(dataset.nodes) || has(both.nodes) || Object.values(both.same).includes(at);
	const inTools = has(inventory.nodes);
	// A record outside of the scope opens the graph that has both.
	const scope: Scope = !at || wanted === 'All' || (wanted === 'Life' ? inLife : inTools) || !(inLife || inTools) ? wanted : 'All';
	const view = url.searchParams.get('view') ?? last?.view ?? 'graph';
	// Saved links to the old map open the new one.
	if (view === 'map' && scope !== 'Technology') redirect(307, mapHref(at));
	return {
		dataset, technology: inventory, bridge: both, offered: offered(), scope, by, at: inLife || inTools ? at : '',
		q: url.searchParams.get('q')?.trim() ?? '',
		version: at.startsWith('package:') ? url.searchParams.get('version') : null,
		view: view === 'outlines' && scope !== 'Technology' ? 'Map' : view === 'list' ? 'List' : 'Graph',
		flat: view !== 'space',
		impact: url.searchParams.get('impact') === '1'
	};
};

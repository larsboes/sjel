/** The project map for the native apps, without a layout. A link names its ends by their place in `nodes`, because the IDs would be most of the answer. */
import { graph, nodeId } from '#lib/server/map/map.js';
import { sources } from '#lib/server/overview/copies.js';
import type { loadAll } from '#lib/server/overview/views.js';

export const SCHEMA = 1;

export function mapCopy(all: ReturnType<typeof loadAll>, now: number) {
	const { nodes, edges } = graph(all);
	const place = new Map(nodes.map(({ id }, i) => [id, i]));
	const verdicts = new Map((all.stack?.technologies ?? []).map((t) => [nodeId('technology', t.name), t]));
	return {
		schema: SCHEMA,
		saved_at: now,
		sources: sources(all, ['stack', 'stars']),
		// Without a verdict, both are left out.
		nodes: nodes.map((n) => {
			const { verdict, proposed } = verdicts.get(n.id) ?? {};
			return { ...n, ...(verdict && { verdict }), ...(verdict && proposed && { proposed }) };
		}),
		// Most links have no version and are stated in a note, so both are left out then.
		links: edges.map(({ from, to, relation, inferred, version }) => ({
			from: place.get(from)!, to: place.get(to)!, relation, ...(inferred && { inferred }), ...(version && { version })
		}))
	};
}

import type { Database } from 'bun:sqlite';
import { connections } from '#lib/explore/relations.js';
import type { ExploreData } from '#lib/explore/types.js';
import { RequestError } from '../body.js';
import { checked } from '../records/requests.js';
import { filled, flag, integer, object } from '../shape.js';

export const readChange = checked(object({ from: filled, to: filled, relation: filled, active: flag, revision: integer }));
type Change = ReturnType<typeof readChange>;

/** Only explicit user decisions live here. Hidden or deleted endpoints never appear in the projection. */
export function decisions(db: Database, people: boolean) {
	return db
		.query<Change, []>(
			`select source as "from", target as "to", relation, active, max(revision) as revision
		from explore_changes ${people ? '' : "where source not like 'person:%' and target not like 'person:%'"}
		group by source, target, relation`
		)
		.all()
		.map((row) => ({ ...row, active: Boolean(row.active) }));
}

export function changeLink(db: Database, data: ExploreData, login: string, change: Change) {
	const { from, to, relation, active, revision } = change;
	const a = data.nodes.find((n) => n.id === from);
	const b = data.nodes.find((n) => n.id === to);
	if (!a || !b || from === to || !connections.some((c) => c.from === a.kind && c.to === b.kind && c.relation === relation))
		throw new RequestError(422, 'Choose two different records and a valid connection.');
	const before = db
		.query<{ revision: number; active: number }, [string, string, string]>(
			'select revision, active from explore_changes where source = ? and target = ? and relation = ? order by revision desc limit 1'
		)
		.get(from, to, relation);
	// A first "not related" in Reading rejects a suggestion without adding an edge.
	const rejection = relation === 'about' && !before && !active;
	if ((before?.revision ?? 0) !== revision || (!rejection && Boolean(before?.active) === active))
		throw new RequestError(409, 'This link has changed. Reload to see it.');
	const result = db
		.query('insert into explore_changes (source,target,relation,active,changed_at,login) values (?,?,?,?,?,?)')
		.run(from, to, relation, Number(active), new Date().toISOString(), login);
	return { revision: Number(result.lastInsertRowid) };
}

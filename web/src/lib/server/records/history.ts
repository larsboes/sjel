import type { Database } from 'bun:sqlite';
import { connections, relations } from '#lib/explore/relations.js';
import { isKind, type RecordKind } from './fields.js';

export type HistoryItem =
	| {
			type: 'record';
			id: string;
			batch: string;
			kind: RecordKind;
			recordId: string;
			action: 'added' | 'changed' | 'removed';
			changedAt: string;
			login: string;
			canUndo: boolean;
	  }
	| {
			type: 'link';
			id: string;
			from: string;
			to: string;
			relation: string;
			label: string;
			active: boolean;
			revision: number;
			changedAt: string;
			login: string;
	  }
	| {
			type: 'trip';
			id: string;
			tripId: string;
			revision: number;
			summary: string;
			changedAt: string;
	  };

const NODE_PREFIX: Record<string, string> = {
	items: 'gear',
	people: 'person',
	places: 'place',
	tasks: 'task',
	goals: 'goal',
	pins: 'pin',
	events: 'event',
	outfits: 'outfit',
	recipes: 'recipe',
	projects: 'project',
	hours: 'hours',
	reading: 'reading',
	applications: 'application',
	books: 'book',
	trip: 'trip'
};

const relationLabel = (relation: string): string => {
	const found = connections.find((c) => c.relation === relation);
	if (found) return found.label;
	if (Object.hasOwn(relations, relation)) return relations[relation as keyof typeof relations].label;
	return relation;
};

type ChangeRow = {
	id: number;
	batch: string;
	kind: string;
	record_id: string;
	changed_at: string;
	login: string;
	before: string | null;
	revision_after: string | null;
};

type ExploreRow = {
	revision: number;
	source: string;
	target: string;
	relation: string;
	active: number;
	changed_at: string;
	login: string;
};

/**
 * Unified read-only activity log across `record_changes`, `explore_changes`, and `trip_plans`.
 * Global listings exclude `people` and `person:` links unless the caller asks for one specific record.
 */
export function historyOf(
	db: Database,
	options: { kind?: string; id?: string; limit?: number; includePeople?: boolean } = {}
): HistoryItem[] {
	const limit = Math.max(1, Math.min(options.limit ?? 25, 100));
	const single = Boolean(options.kind && options.id);
	const items: HistoryItem[] = [];

	const recordRows = single
		? db
				.query<ChangeRow, [string, string, number]>(
					'select id, batch, kind, record_id, changed_at, login, before, revision_after from record_changes where kind = ? and record_id = ? order by id desc limit ?'
				)
				.all(options.kind!, options.id!, limit)
		: db
				.query<ChangeRow, [number]>(
					`select id, batch, kind, record_id, changed_at, login, before, revision_after from record_changes ${
						options.includePeople ? '' : "where kind <> 'people'"
					} order by id desc limit ?`
				)
				.all(limit);

	for (const row of recordRows) {
		if (!isKind(row.kind)) continue;
		const action: 'added' | 'changed' | 'removed' =
			row.before === null ? 'added' : row.revision_after === null ? 'removed' : 'changed';
		items.push({
			type: 'record',
			id: `rec:${row.id}`,
			batch: row.batch,
			kind: row.kind,
			recordId: row.record_id,
			action,
			changedAt: row.changed_at,
			login: row.login,
			canUndo: true
		});
	}

	const nodeKey =
		options.kind && options.id && NODE_PREFIX[options.kind]
			? `${NODE_PREFIX[options.kind]}:${options.id}`
			: null;

	const linkRows =
		single && nodeKey
			? db
					.query<ExploreRow, [string, string, number]>(
						'select revision, source, target, relation, active, changed_at, login from explore_changes where source = ? or target = ? order by revision desc limit ?'
					)
					.all(nodeKey, nodeKey, limit)
			: db
					.query<ExploreRow, [number]>(
						`select revision, source, target, relation, active, changed_at, login from explore_changes ${
							options.includePeople ? '' : "where source not like 'person:%' and target not like 'person:%'"
						} order by revision desc limit ?`
					)
					.all(limit);

	for (const row of linkRows) {
		items.push({
			type: 'link',
			id: `lnk:${row.revision}`,
			from: row.source,
			to: row.target,
			relation: row.relation,
			label: relationLabel(row.relation),
			active: Boolean(row.active),
			revision: row.revision,
			changedAt: row.changed_at,
			login: row.login
		});
	}

	if (options.kind === 'trip' && options.id) {
		const revisions = db
			.query<{ revision: number; summary: string; saved_at: string }, [string, number]>(
				'select revision, summary, saved_at from trip_plans where trip_id = ? order by revision desc limit ?'
			)
			.all(options.id, limit);
		for (const row of revisions) {
			items.push({
				type: 'trip',
				id: `trip:${row.revision}`,
				tripId: options.id,
				revision: row.revision,
				summary: row.summary || `Revision ${row.revision}`,
				changedAt: row.saved_at
			});
		}
	}

	items.sort((a, b) => b.changedAt.localeCompare(a.changedAt));
	return items.slice(0, limit);
}

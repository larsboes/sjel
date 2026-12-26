import type { Area } from '../database.js';

/** Not used since `record_changes` keeps the changes of every kind. The table stays, because an older release reads it. */
export const gear: Area = {
	name: 'gear',
	migrations: [
		{
			name: 'changes of items',
			// The state before each change, so that a change can go back and nothing is lost.
			sql: `
				create table gear_changes (
					id integer primary key,
					batch text not null,
					item_id text not null,
					changed_at text not null,
					login text not null,
					fields_before text not null check (json_valid(fields_before)),
					links_before text not null check (json_valid(links_before)),
					revision_before text not null,
					revision_after text not null
				) strict;
				create index gear_changes_batch on gear_changes (batch);
				create index gear_changes_item on gear_changes (item_id, id);`
		}
	]
};

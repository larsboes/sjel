import type { Area } from '../database.js';

/**
 * The plan of a trip is one document. Each change adds a revision and none is replaced, so an earlier state can
 * always come back. The records of the vault stay as they were imported. A trip from the app has no record.
 */
export const trips: Area = {
	name: 'trips',
	migrations: [
		{
			name: 'plans and packing',
			sql: `
				create table trip_plans (
					trip_id text not null,
					revision integer not null check (revision > 0),
					plan text not null check (json_valid(plan)),
					summary text not null,
					saved_at text not null,
					primary key (trip_id, revision)
				) strict;
				create table trip_packing (
					trip_id text not null,
					id text not null,
					position integer not null,
					item_id text,
					name text not null,
					count integer not null check (count > 0),
					packed integer not null check (packed in (0, 1)),
					primary key (trip_id, id)
				) strict;
				create unique index trip_packing_item on trip_packing (trip_id, item_id) where item_id is not null;`
		},
		{
			// The plan and the packing list stay, so a deleted trip can come back.
			name: 'deleted trips',
			sql: 'create table trip_deleted (trip_id text primary key, deleted_at text not null) strict;'
		},
		{
			// Optional idempotency key so a lost response never triggers a false conflict.
			name: 'change id on plans',
			sql: `
				alter table trip_plans add column change_id text;
				create unique index trip_plans_change_id on trip_plans (trip_id, change_id) where change_id is not null;`
		},
		{
			// A fact about a journey and not a part of its plan, so it needs no revision. A wrong one is only hidden.
			name: 'arrivals',
			sql: `
				create table trip_arrivals (
					trip_id text not null,
					item_id text not null,
					arrived_at text not null,
					planned_at text not null,
					details text not null check (json_valid(details)),
					removed integer not null check (removed in (0, 1)),
					primary key (trip_id, item_id, arrived_at)
				) strict;`
		}
	]
};

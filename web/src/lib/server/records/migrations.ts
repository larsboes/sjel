import type { Area } from '../database.js';

/** `extra` keeps the fields that the app has no column for, so an import never loses one. */
const recordTable = (name: string) => `
	create table ${name} (
		id text primary key,
		source text not null,
		name text not null,
		fields text not null check (json_valid(fields)),
		text text not null,
		links text not null check (json_valid(links)),
		extra text not null check (json_valid(extra)),
		hash text not null,
		imported_at text not null
	) strict;`;

export const records: Area = {
	name: 'records',
	migrations: [
		{
			name: 'items, places, people and trips',
			sql: `
				${['items', 'places', 'people', 'trips'].map(recordTable).join('')}
				create table record_owners (
					kind text primary key,
					owner text not null check (owner in ('vault', 'app'))
				) strict;
				insert into record_owners values
					('items', 'vault'), ('places', 'vault'), ('people', 'vault'), ('trips', 'vault');
				create table trip_days (
					trip_id text not null references trips (id) on delete cascade,
					position integer not null,
					day integer not null,
					date text,
					title text,
					text text not null,
					source text not null,
					fields text not null check (json_valid(fields)),
					links text not null check (json_valid(links)),
					extra text not null check (json_valid(extra)),
					primary key (trip_id, position)
				) strict;
				create table trip_stops (
					trip_id text not null,
					day_position integer not null,
					position integer not null,
					place_id text not null references places (id),
					primary key (trip_id, day_position, position),
					foreign key (trip_id, day_position)
						references trip_days (trip_id, position) on delete cascade
				) strict;
				create index trip_stops_place on trip_stops (place_id);`
		},
		{
			name: 'changes of records',
			// The row before each change, so that a change can go back and nothing is lost. A new record has none.
			sql: `
				create table record_changes (
					id integer primary key,
					batch text not null,
					kind text not null,
					record_id text not null,
					changed_at text not null,
					login text not null,
					before text check (before is null or json_valid(before)),
					revision_after text
				) strict;
				create index record_changes_batch on record_changes (batch);
				create index record_changes_record on record_changes (kind, record_id, id);`
		},
		{
			name: 'tasks',
			// They were never imported from a bundle of the vault, so the app owns them from the start.
			sql: `${recordTable('tasks')} insert into record_owners values ('tasks', 'app');`
		},
		{
			name: 'goals and pins',
			sql: `${['goals', 'pins'].map(recordTable).join('')} insert into record_owners values ('goals', 'app'), ('pins', 'app');`
		},
		{
			name: 'confirmed connections',
			sql: `create table explore_changes (
				revision integer primary key,
				source text not null,
				target text not null,
				relation text not null,
				active integer not null check (active in (0,1)),
				changed_at text not null,
				login text not null
			) strict;
			create index explore_pair on explore_changes (source, target, relation, revision);`
		},
		{
			name: 'events and outfits',
			sql: `${['events', 'outfits'].map(recordTable).join('')} insert into record_owners values ('events', 'app'), ('outfits', 'app');`
		},
		{
			name: 'projects',
			sql: `${recordTable('projects')} insert into record_owners values ('projects', 'app');`
		},
		{
			name: 'hours',
			sql: `${recordTable('hours')} insert into record_owners values ('hours', 'app');`
		},
		{
			name: 'reading',
			sql: `${recordTable('reading')}
				insert into record_owners values ('reading', 'app');
				create unique index reading_key on reading(fields ->> 'key');
				create table reading_metadata (
					key text primary key,
					data text not null check (json_valid(data))
				) strict;`
		},
		{
			name: 'applications and books',
			sql: `${['applications', 'books'].map(recordTable).join('')} insert into record_owners values ('applications', 'app'), ('books', 'app');`
		},
		{
			name: 'recipes',
			sql: `${recordTable('recipes')} insert into record_owners values ('recipes', 'app');`
		}
	]
};

import type { Area } from '../database.js';

export const finance: Area = {
	name: 'finance',
	migrations: [
		{
			name: 'securities by day',
			sql: `create table securities_days (
				day text primary key,
				value_eur text not null,
				cost_eur text,
				accounts text not null,
				saved_at text not null
			) strict;`
		},
		{
			name: 'saved funding scenarios',
			sql: `create table finance_scenarios (
				id text primary key,
				saved_at text not null,
				login text not null,
				request_hash text not null,
				snapshot text not null check (json_valid(snapshot))
			) strict;
			create table finance_scenario_events (
				revision integer primary key,
				scenario text not null references finance_scenarios(id),
				archived integer not null check (archived in (0, 1)),
				changed_at text not null,
				login text not null
			) strict;
			create index scenario_events on finance_scenario_events(scenario, revision);`
		}
	]
};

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
		},
		{
			name: 'verified securities accounts',
			// Old app versions write five columns. Keep that contract and invalidate evidence on every correction.
			sql: `create table securities_coverage (
				day text primary key references securities_days(day) on delete cascade,
				scope text not null
			) strict;
			create trigger invalidate_coverage after update on securities_days begin
				delete from securities_coverage where day = old.day;
			end;`
		},
		{
			name: 'draft of the investment plan',
			sql: `create table finance_draft (
				id integer primary key check (id = 1),
				revision text not null,
				answered integer not null,
				draft text not null check (json_valid(draft)),
				saved_at text not null,
				login text not null
			) strict;`
		},
		{
			name: 'investment ideas',
			// Each save is a new row, so a change never loses what stood there before.
			sql: `create table finance_idea_versions (
				revision integer primary key,
				idea text not null,
				removed integer not null check (removed in (0, 1)),
				content text not null check (json_valid(content)),
				saved_at text not null,
				login text not null
			) strict;
			create index idea_versions on finance_idea_versions(idea, revision);`
		}
	]
};

import type { Area } from '../database.js';

export const projects: Area = {
	name: 'projects',
	migrations: [
		{
			name: 'next steps',
			sql: `create table next_steps (
				note text primary key,
				was text not null,
				next text not null,
				given_at text not null,
				problem text
			) strict;`
		},
		{
			name: 'project text',
			sql: `create table project_text (
				note text primary key,
				id text not null,
				was text not null,
				body text not null,
				problem text
			) strict;`
		}
	]
};

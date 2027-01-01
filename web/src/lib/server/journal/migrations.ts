import type { Area } from '../database.js';

export const journal: Area = {
	name: 'journal',
	migrations: [
		{
			name: 'entries and texts',
			sql: `create table journal_entries (
				id text primary key,
				day text not null,
				time text not null,
				text text not null
			) strict;
			create table journal_text (
				note text primary key,
				id text not null,
				was text not null,
				body text not null,
				problem text
			) strict;`
		}
	]
};

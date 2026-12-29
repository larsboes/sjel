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
		}
	]
};

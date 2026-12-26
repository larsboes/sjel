import type { Area } from '../database.js';

export const settings: Area = {
	name: 'settings',
	migrations: [
		{
			name: 'settings',
			sql: `create table settings (
				name text primary key,
				value text not null,
				saved_at text not null
			) strict;`
		}
	]
};

import type { Area } from '../database.js';

export const answers: Area = {
	name: 'answers',
	migrations: [
		{
			name: 'answers',
			sql: `create table decision_answers (
				id text primary key,
				evidence text not null,
				answer text not null,
				given_at text not null,
				problem text
			) strict;`
		}
	]
};

import type { Area } from '../database.js';

export const rooms: Area = {
	name: 'rooms',
	migrations: [
		{
			name: 'scans and layouts',
			// A scan never changes. A layout only says where its furniture would go.
			sql: `
				create table room_scans (
					flat text not null,
					stamp text not null,
					content text not null check (json_valid(content)),
					hash text not null,
					login text not null,
					received_at text not null,
					primary key (flat, stamp)
				) strict;
				create table room_layouts (
					id text primary key,
					flat text not null,
					stamp text not null,
					name text not null,
					revision integer not null,
					content text not null check (json_valid(content)),
					login text not null,
					updated_at text not null,
					foreign key (flat, stamp) references room_scans (flat, stamp)
				) strict;
				create unique index room_layouts_name on room_layouts (flat, stamp, name collate nocase);`
		},
		{
			name: 'photoreal rooms',
			// The files are in media/rooms. `source` is the SHA-256 of the trained splat, so the Mac knows what is here.
			// `start` is where a photo was taken: x, y, z, and the turns to the side and up in radians.
			sql: `
				create table room_splats (
					flat text not null,
					stamp text not null,
					source text not null,
					file text not null,
					start text not null check (json_valid(start)),
					login text not null,
					received_at text not null,
					primary key (flat, stamp),
					foreign key (flat, stamp) references room_scans (flat, stamp)
				) strict;`
		},
		{
			name: 'which way furniture looks',
			// RoomPlan does not say it. The Mac reads it from the LiDAR points: a piece and a step along its width and depth.
			sql: `
				create table room_fronts (
					flat text not null,
					stamp text not null,
					content text not null check (json_valid(content)),
					login text not null,
					received_at text not null,
					primary key (flat, stamp),
					foreign key (flat, stamp) references room_scans (flat, stamp)
				) strict;`
		}
	]
};

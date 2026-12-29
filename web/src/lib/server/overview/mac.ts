import {
	flag,
	integer,
	list,
	nullable,
	object,
	optional,
	text,
	type Of
} from '../shape.js';

/** Read-only Mac services, ports and outdated Homebrew packages. Never contains command, path or PID. */
export const machine = object({
	schema_version: (value: unknown, path: string) => {
		if (value !== 1) throw new Error(`${path}: expected schema_version 1`);
		return 1 as const;
	},
	generated: text,
	ports: optional(
		list(
			object({
				title: text,
				process: text,
				endpoints: list(text),
				exposure: text,
				owner: text,
				attention: optional(flag, false)
			})
		),
		[]
	),
	services: optional(
		list(
			object({
				title: text,
				label: text,
				kind: text,
				state: text,
				owner: text,
				attention: optional(flag, false)
			})
		),
		[]
	),
	outdated: optional(
		nullable(
			list(
				object({
					name: text,
					kind: text,
					current: text,
					latest: text
				})
			)
		),
		null
	)
});

/** Read-only summary of disk storage usage from `mac/Sjel/storage-report --json`. */
export const storage = object({
	schema_version: (value: unknown, path: string) => {
		if (value !== 1) throw new Error(`${path}: expected schema_version 1`);
		return 1 as const;
	},
	generated: text,
	rows: optional(
		list(
			object({
				label: text,
				bytes: integer,
				group: optional(text, ''),
				delta_bytes: optional(nullable(integer), null)
			})
		),
		[]
	),
	free_bytes: optional(nullable(integer), null),
	total_bytes: optional(nullable(integer), null)
});

export type MachineSnapshot = Of<typeof machine>;
export type StorageSnapshot = Of<typeof storage>;

import { complete, problems } from '#lib/atlas/model.js';
import type { Atlas } from '#lib/atlas/types.js';
import { activity } from '../activity/schema.js';
import { combine, read } from '../atlas/parse.js';
import { finance } from './finance.js';
import { machine, storage } from './mac.js';
import { journalNote } from '../journal/views.js';
import { note } from './notes.js';
import { templates } from './templates.js';
import { task } from './tasks.js';
import { studio } from '../studio.js';
import {
	exactly,
	filled,
	flag,
	integer,
	list,
	nullable,
	number,
	object,
	optional,
	record,
	ShapeError,
	text,
	type Of,
	type Shape
} from '../shape.js';

/** `decisions.json` from `publish_decisions` in security/report.py. */
const decisions = object({
	schema_version: exactly(2),
	scanned: optional(nullable(text), null),
	scope_times: optional(record(number), {}),
	scan_errors: integer,
	status: optional(text, 'unknown'),
	headline: optional(text, ''),
	action_items: list(
		object({
			id: text,
			target: text,
			title: text,
			why: text,
			action_command: optional(text, ''),
			score: number,
			hard_gate: flag,
			/** What the owner can answer from another device, for exactly this evidence. */
			answers: optional(list(object({ id: text, label: text, effect: optional(text, '') })), []),
			evidence: optional(text, '')
		})
	),
	// Null means that the project list was not measured with this scan.
	projects: nullable(
		list(
			object({
				name: text,
				policy: text,
				updates: list(
					object({
						package: text,
						current: text,
						latest: text,
						severity: text,
						vuln: optional(text, ''),
						route: optional(text, ''),
						reason: optional(text, '')
					})
				)
			})
		)
	)
});

const reference = object({ name: text, inferred: flag });

/** `stack.json` from security/stack.py. */
const stack = object({
	schema_version: exactly(1),
	generated: text,
	technologies: list(
		object({
			name: text,
			note: text,
			area: text,
			use: text,
			because: text,
			where: text,
			verdict: text,
			proposed: flag,
			instead_of: list(reference),
			connects_to: list(reference),
			packages: list(text),
			links: list(text),
			installed: text,
			projects: list(
				object({
					name: text,
					findings: integer,
					uses: list(object({ id: text, folder: text, spec: text, versions: list(text) }))
				})
			),
			findings: list(
				object({
					target: text,
					// The project inside the target, when the scan knows it.
					project: optional(text, ''),
					package: text,
					version: text,
					severity: text,
					vuln: text,
					fixed_in: text,
					url: text,
					urgent: flag
				})
			)
		})
	)
});

/** `stars.json` from security/stars.py. */
const stars = object({
	schema_version: exactly(1),
	generated: text,
	repositories: list(
		object({
			name: text,
			description: text,
			language: text,
			topics: list(text),
			license: optional(text, ''),
			pushed: optional(text, ''),
			stars: integer,
			archived: flag,
			private: flag,
			starred_at: text,
			own: flag,
			fork: text,
			contributed: nullable(record(integer)),
			uses: list(object({ by: text, package: text })),
			technology: text,
			verdict: text,
			radar: text
		})
	),
	packages: list(
		object({
			id: text,
			name: text,
			kind: text,
			description: text,
			repository: text,
			uses: list(object({ by: text, version: text })),
			technology: text,
			verdict: text,
			findings: record(integer)
		})
	),
	/** Project to group, as the Mac sorts them. A key that ends in "/" is a whole folder. */
	groups: optional(record(text), {})
});

const tasks = object({ schema_version: exactly(1), generated: text, tasks: list(task) });
/** `web/push-snapshots --refresh` sends the times. Before `since` and after `checked` nobody knows whether a backup ran. */
const backups = object({
	schema_version: exactly(1), generated: text,
	backups: list(object({ name: filled, since: nullable(text), checked: nullable(text), runs: list(text) }))
});
const nightly = object({ schema_version: exactly(1), generated: text, failed: list(text) });
const notes = object({ schema_version: exactly(1), generated: text, notes: list(note) });
/** Outside a vault, only links to other notes need the former vault name. */
const journal = object({ schema_version: exactly(1), generated: text, vault: text, linkVault: optional(text, ''), root: text, notes: list(journalNote) });

/** The YAML files of the atlas in their order. One parser reads them, and a mistake is refused with its place. */
const things: Shape<Atlas> = (value, path) => {
	const files = list(object({ name: text, content: text }))(value, path);
	try {
		const source = combine(...files.map((file) => read(file.content, file.name)));
		const wrong = problems(source);
		if (wrong.length) throw new Error(wrong.join(' '));
		return complete(source);
	} catch (error) {
		throw new ShapeError(`The atlas has a mistake. ${(error as Error).message}`);
	}
};
const atlas = object({ schema_version: exactly(1), generated: text, files: things });

const cell = object({ lat: number, lon: number });
const locationFields = object({ id: text, name: text, lat: number, lon: number, source: text });
function filmLocation(value: unknown, path: string) {
	const row = locationFields(value, path);
	const { id, name, lat, lon, source } = row;
	if (!/^[0-9a-f]{32}$/.test(id) || !name.trim() || Array.from(name).length > 100)
		throw new ShapeError(`${path} needs an area ID and name.`);
	if (Math.abs(lat) > 90 || Math.abs(lon) > 180 || (!lat && !lon) ||
		[lat, lon].some((n) => Math.round(n * 100) / 100 !== n))
		throw new ShapeError(`${path} needs approximate coordinates rounded to two decimals.`);
	if (source !== 'event' && source !== 'notes' && source !== 'landmark')
		throw new ShapeError(`${path}.source must be event, notes or landmark.`);
	return { id, name, lat, lon, source } as const;
}
const films = object({
	schema_version: exactly(1), generated: text,
	films: list(object({
		id: text, title: text, month: text, status: text, points: list(cell), maps: optional(list(cell), []),
		locations: optional(list(filmLocation), [])
	})),
	destinations: optional(list(object({
		id: text, name: text, country: text, level: text, lat: number, lon: number, terms: optional(list(text), [])
	})), [])
});

export const SCHEMAS = { films, decisions, stack, stars, tasks, notes, journal, nightly, backups, atlas, templates, finance, machine, storage, activity, studio };
export type SnapshotName = keyof typeof SCHEMAS;
export type Snapshot<N extends SnapshotName> = Of<(typeof SCHEMAS)[N]>;

export type Decisions = Snapshot<'decisions'>;
export type Stack = Snapshot<'stack'>;
export type Stars = Snapshot<'stars'>;
export type Templates = Snapshot<'templates'>;

export function isSnapshotName(name: string): name is SnapshotName {
	return Object.hasOwn(SCHEMAS, name);
}

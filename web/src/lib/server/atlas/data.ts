import type { Database } from 'bun:sqlite';
import type { DataField, DataLink, DataModel, DataTable } from '#lib/atlas/data.js';
import { FIELDS, isKind } from '../records/fields.js';

type About = {
	title: string;
	summary: string;
	/** Links that the database does not know, from a field to tables. */
	links?: Record<string, string[]>;
};

/**
 * What the schema cannot say. Everything else comes from the database itself, so a new column shows without a change
 * here. A test fails when a table is missing.
 */
export const ABOUT: Record<string, Record<string, About>> = {
	Finance: {
		securities_days: { title: 'Broker values', summary: 'The value and cost of the portfolio on each valuation date.' },
		securities_coverage: { title: 'Verified accounts', summary: 'The set of securities accounts that reported complete values for the same day.' },
		finance_scenarios: { title: 'Funding scenarios', summary: 'A dated copy of selected goals, assumptions and monthly results.' },
		finance_scenario_events: { title: 'Scenario history', summary: 'Each time a saved comparison was archived or restored.' }
	},
	Trips: {
		trip_plans: { title: 'Trip plan', summary: 'The whole plan as one document. Each change adds a revision.', links: { trip_id: ['trips'] } },
		trip_packing: { title: 'Packing line', summary: 'One thing to pack, with its count and tick.', links: { trip_id: ['trips'], item_id: ['items'] } },
		trip_arrivals: { title: 'Arrival', summary: 'When a journey of the plan really arrived. The iPhone sends it.', links: { trip_id: ['trips'] } },
		trip_days: { title: 'Imported day', summary: 'A day as the vault had it. The plan starts from it.' },
		trip_stops: { title: 'Imported stop', summary: 'A place on an imported day.' },
		trip_deleted: { title: 'Deleted trip', summary: 'Hides a trip. Its plan stays, so it can come back.', links: { trip_id: ['trips'] } }
	},
	Records: {
		explore_changes: { title: 'Connections', summary: 'Each addition or removal of a confirmed connection between records.' },
		trips: { title: 'Imported trip', summary: 'A trip as the vault had it. A trip made in the app has only a plan.' },
		places: { title: 'Place', summary: 'Somewhere to go, with its position.' },
		items: { title: 'Item', summary: 'A thing that I own or want.', links: { container: ['items'] } },
		people: { title: 'Person', summary: 'Somebody I know.' },
		tasks: { title: 'Task', summary: 'Something to do, with its project and steps.', links: { goal: ['goals'] } },
		goals: { title: 'Goal', summary: 'Something that I want, with the reason and the sign that it is done.', links: { cover: ['pins'], pins: ['pins'] } },
		pins: { title: 'Pin', summary: 'A picture, line or link on the board, with its place there.' },
		events: { title: 'Event', summary: 'Something to go to, from a link, with my verdict.' },
		outfits: { title: 'Outfit', summary: 'Clothes that go together, and when I wore them.', links: { pieces: ['items'] } },
		projects: { title: 'Project', summary: 'The state, priority and next step of something that I work on. Its text is a note.', links: { goal: ['goals'] } },
		hours: { title: 'Hours', summary: 'When I work and when I have time, for a weekday or one date.' },
		reading: { title: 'Reading', summary: 'One entry per saved link, with its sources and review state.' },
		reading_metadata: { title: 'Reading metadata', summary: 'Cached public information about a saved link.' }
	},
	Rooms: {
		room_scans: { title: 'Room scan', summary: 'What the phone measured. It never changes.' },
		room_layouts: { title: 'Room layout', summary: 'Where the furniture of a scan would go.' },
		room_splats: { title: 'Photoreal room', summary: 'Which trained splat a room shows. The file is beside the database.' },
		room_fronts: { title: 'Furniture fronts', summary: 'Which way a sofa of a scan looks, from its LiDAR points.' }
	},
	Upkeep: {
		record_changes: { title: 'Change', summary: 'The record before each change, for undo.', links: { record_id: ['items', 'places', 'people', 'tasks', 'goals', 'pins', 'events', 'outfits', 'projects', 'hours', 'reading'] } },
		record_owners: { title: 'Owner', summary: 'Whether the vault or the app may change a kind of record.' },
		gear_changes: { title: 'Old change', summary: 'No longer used. An older release reads it.', links: { item_id: ['items'] } },
		decision_answers: { title: 'Answer', summary: 'My answer to a security decision, until the Mac applies it.' },
		project_text: { title: 'Project text', summary: 'A proposed change to the text of a project note, until the Mac writes it.' },
		next_steps: { title: 'Next step', summary: 'A new next step for a project note, until the Mac writes it there.' },
		settings: { title: 'Setting', summary: 'A value by its name.' }
	}
};

const label = (name: string) => name.replaceAll('_', ' ').replace(/^./, (c) => c.toUpperCase());
const TYPES: Record<string, string> = { TEXT: 'text', INTEGER: 'whole number', REAL: 'number', BLOB: 'bytes' };

type Column = { name: string; type: string; notnull: number; pk: number };
type Key = { id: number; table: string; from: string };

/** Only the shape and the number of rows. No value of a record leaves the database here. */
export function dataModel(db: Database): DataModel {
	const tables: DataTable[] = [];
	const links: DataLink[] = [];
	const owners = new Map(
		db.query<{ kind: string; owner: 'vault' | 'app' }, []>('select kind, owner from record_owners').all().map((r) => [r.kind, r.owner])
	);
	for (const [group, members] of Object.entries(ABOUT)) {
		for (const [id, about] of Object.entries(members)) {
			const fields = db
				.query<Column, [string]>('select name, type, "notnull", pk from pragma_table_info(?)')
				.all(id)
				.map((c): DataField => ({
					name: c.name,
					label: label(c.name),
					type: TYPES[c.type.toUpperCase()] ?? c.type.toLowerCase(),
					key: c.pk > 0,
					optional: !c.notnull && !c.pk
				}));
			if (!fields.length) continue;
			const inside = isKind(id)
				? Object.entries(FIELDS[id]).map(([name, f]): DataField => ({ name, label: f.label, type: f.type, key: false, optional: true }))
				: [];
			// The name is a key of ABOUT, never a text from outside.
			const rows = db.query<{ n: number }, []>(`select count(*) as n from "${id}"`).get()!.n;
			tables.push({ id, title: about.title, summary: about.summary, group, rows, owner: owners.get(id) ?? null, fields, inside });

			const keys = new Map<number, Key[]>();
			for (const key of db.query<Key, [string]>('select id, "table", "from" from pragma_foreign_key_list(?) order by id, seq').all(id))
				keys.set(key.id, [...(keys.get(key.id) ?? []), key]);
			for (const parts of keys.values())
				links.push({ from: id, to: parts[0]!.table, via: parts.map((k) => k.from).join(', '), enforced: true });
			for (const [via, targets] of Object.entries(about.links ?? {}))
				for (const to of targets) links.push({ from: id, to, via, enforced: false });
		}
	}
	return { groups: Object.keys(ABOUT), tables, links };
}

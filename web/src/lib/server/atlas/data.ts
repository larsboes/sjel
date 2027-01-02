import type { Database } from 'bun:sqlite';
import type { BrokenRef, DataField, DataHealth, DataLink, DataModel, DataTable } from '#lib/atlas/data.js';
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
		finance_scenario_events: { title: 'Scenario history', summary: 'Each time a saved comparison was archived or restored.' },
		finance_draft: { title: 'Draft of the investment plan', summary: 'The unfinished answers, until the plan is saved on the Mac. This view never shows them.' },
		finance_idea_versions: { title: 'Investment ideas', summary: 'Every saved version of an idea: what speaks for it, what against it, and its state.' }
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
		applications: { title: 'Application', summary: 'A programme, scholarship or job that I apply for, with its state and deadline.', links: { goal: ['goals'] } },
		books: { title: 'Book', summary: 'A book that I want to read, or have read, with the idea that I carry from it.', links: { goal: ['goals'] } },
		reading_metadata: { title: 'Reading metadata', summary: 'Cached public information about a saved link.' }
	},
	Rooms: {
		room_scans: { title: 'Room scan', summary: 'What the phone measured. It never changes.' },
		room_layouts: { title: 'Room layout', summary: 'Where the furniture of a scan would go.' },
		room_splats: { title: 'Photoreal room', summary: 'Which trained splat a room shows. The file is beside the database.' },
		room_fronts: { title: 'Furniture fronts', summary: 'Which way a sofa of a scan looks, from its LiDAR points.' }
	},
	Upkeep: {
		record_changes: { title: 'Change', summary: 'The record before each change, for undo.', links: { record_id: ['items', 'places', 'people', 'tasks', 'goals', 'pins', 'events', 'outfits', 'projects', 'hours', 'reading', 'applications', 'books'] } },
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
	const latest = new Map(
		db.query<{ kind: string; at: string }, []>('select kind, max(changed_at) as at from record_changes group by kind').all().map((r) => [r.kind, r.at])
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
			tables.push({ id, title: about.title, summary: about.summary, group, rows, owner: owners.get(id) ?? null, latestChange: latest.get(id) ?? null, fields, inside });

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

/** Counts and lists unresolved soft JSON references and active items missing a room. */
export function ontologyHealth(db: Database): DataHealth {
	const count = (sql: string) => db.query<{ n: number }, []>(sql).get()?.n ?? 0;
	const brokenByKind: Record<string, number> = {};
	const brokenRefs: BrokenRef[] = [];
	const add = (kind: string, n: number) => {
		if (n > 0) brokenByKind[kind] = (brokenByKind[kind] ?? 0) + n;
	};
	const collect = (sql: string, kind: string, field: string, hrefOf: (id: string) => string) => {
		const rows = db.query<{ id: string; name: string; missing: string }, []>(sql).all();
		for (const row of rows) {
			if (brokenRefs.length >= 40) break;
			brokenRefs.push({ kind, id: row.id, name: row.name, field, missingId: row.missing, href: hrefOf(row.id) });
		}
	};

	const taskSql = "from tasks where coalesce(fields ->> 'goal', '') <> '' and not exists (select 1 from goals where goals.id = tasks.fields ->> 'goal')";
	const projectSql = "from projects where coalesce(fields ->> 'goal', '') <> '' and not exists (select 1 from goals where goals.id = projects.fields ->> 'goal')";
	const coverSql = "from goals where coalesce(fields ->> 'cover', '') <> '' and not exists (select 1 from pins where pins.id = goals.fields ->> 'cover')";
	const pinsSql = "from goals, json_each(case when json_type(goals.fields, '$.pins') = 'array' then json_extract(goals.fields, '$.pins') else '[]' end) where value <> '' and not exists (select 1 from pins where pins.id = value)";
	const outfitSql = "from outfits, json_each(case when json_type(outfits.fields, '$.pieces') = 'array' then json_extract(outfits.fields, '$.pieces') else '[]' end) where value <> '' and not exists (select 1 from items where items.id = value)";

	add('task', count(`select count(*) as n ${taskSql}`));
	add('project', count(`select count(*) as n ${projectSql}`));
	add('goal', count(`select count(*) as n ${coverSql}`));
	add('goal', count(`select count(*) as n ${pinsSql}`));
	add('outfit', count(`select count(*) as n ${outfitSql}`));

	collect(`select id, name, fields ->> 'goal' as missing ${taskSql} limit 20`, 'task', 'goal', (id) => `/tasks/${encodeURIComponent(id)}`);
	collect(`select id, name, fields ->> 'goal' as missing ${projectSql} limit 20`, 'project', 'goal', () => '/projects');
	collect(`select id, name, fields ->> 'cover' as missing ${coverSql} limit 20`, 'goal', 'cover', (id) => `/life/goals/${encodeURIComponent(id)}`);
	collect(`select goals.id as id, goals.name as name, cast(value as text) as missing ${pinsSql} limit 20`, 'goal', 'pins', (id) => `/life/goals/${encodeURIComponent(id)}`);
	collect(`select outfits.id as id, outfits.name as name, cast(value as text) as missing ${outfitSql} limit 20`, 'outfit', 'pieces', () => '/gear');

	const missingRoomSql = "from items where coalesce(fields ->> 'status', 'owned') = 'owned' and trim(coalesce(fields ->> 'location', '')) = ''";
	const itemsWithoutRoom = count(`select count(*) as n ${missingRoomSql}`);
	const itemsMissingRoom = db
		.query<{ id: string; name: string }, []>(`select id, name ${missingRoomSql} order by name limit 20`)
		.all()
		.map((r) => ({ id: r.id, name: r.name, href: `/gear/${encodeURIComponent(r.id)}` }));

	const brokenLinks = Object.values(brokenByKind).reduce((sum, n) => sum + n, 0);
	return { brokenLinks, itemsWithoutRoom, brokenByKind, brokenRefs, itemsMissingRoom };
}

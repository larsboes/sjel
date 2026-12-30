import type { Database } from 'bun:sqlite';
import { evaluate, type Projection } from '#lib/life/scenario.js';
import { RequestError } from '../body.js';
import { checked } from '../records/requests.js';
import { hashOf } from '../records/import.js';
import { filled, flag, integer, list, nullable, number, object, optional, text } from '../shape.js';
import type { Planning } from './planning.js';

const parseSave = checked(object({
	id: filled, name: filled, note: text, revision: filled,
	choices: object({
		tracked: optional(flag, false), cash: nullable(number), monthly: number, annual: number, until: integer,
		shock: text, selected: list(filled), later: list(filled)
	})
}));
const parseVisibility = checked(object({ id: filled, revision: integer, archived: flag }));

function capture(plan: Planning, input: ReturnType<typeof parseSave>) {
	if (input.revision !== plan.revision) throw new RequestError(409, 'Goals, dates or portfolio data changed. Reload and review before saving.');
	const result = evaluate(plan, input.choices);
	if (!result) throw new RequestError(422, 'Check the assumptions, selected goals and deadlines.');
	const { assumptions, scenario, flat, stress, fall } = result;
	const outcome = (p: Projection) => ({ last: p.last, gap: p.gap, firstGap: p.firstGap?.month ?? null });
	return {
		version: 1 as const, name: input.name.trim(), note: input.note.trim(), today: plan.today,
		broker: input.choices.cash !== null ? null : input.choices.tracked
			? { day: plan.tracked!.day, scope: plan.tracked!.scope, tracked: true }
			: { day: plan.day!, scope: plan.scope!, tracked: false },
		...assumptions, ...outcome(scenario),
		// Freeze the plotted amounts so a change to the calculator never redraws an old plan.
		balances: scenario.points.map((p) => Math.round(p.balance * 100)),
		gaps: scenario.points.filter((p) => p.gap).map(({ month, gap }) => ({ month, gap })),
		flat: outcome(flat),
		stress: stress && fall ? { ...outcome(stress), ...fall, asOf: plan.riskDay } : null
	};
}

export type SavedScenario = ReturnType<typeof capture> & { id: string; savedAt: string; revision: number; archived: boolean };
type Row = { id: string; saved_at: string; snapshot: string; revision: number; archived: number };

const fromScenarios = `
		from finance_scenarios s left join finance_scenario_events e on e.revision = (
			select max(revision) from finance_scenario_events where scenario = s.id
		)`;
const newest = ' order by s.saved_at desc, s.rowid desc';

/** The weekly review never loads or returns balances. */
export function fundingReview(db: Database) {
	return db.query<{ saved: string; gap: number | null }, []>(
		`select s.saved_at as saved, s.snapshot ->> 'firstGap' as gap ${fromScenarios}
		 where coalesce(e.archived, 0) = 0 ${newest} limit 1`).get();
}

export function scenarios(db: Database): SavedScenario[] {
	return db.query<Row, []>(`select s.id, s.saved_at, s.snapshot, coalesce(e.revision, 0) as revision, coalesce(e.archived, 0) as archived
		${fromScenarios} ${newest}`).all().map(({ id, saved_at, snapshot, revision, archived }) =>
		({ ...JSON.parse(snapshot), id, savedAt: saved_at, revision, archived: !!archived }));
}

/** A retry after a lost response returns the original save, even if the source changed meanwhile. */
export function saveScenario(db: Database, login: string, value: unknown, current: () => Planning) {
	const input = parseSave(value);
	if (!/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(input.id) || input.name.length > 80 || input.note.length > 500)
		throw new RequestError(422, 'Use a UUID, a name up to 80 characters and a note up to 500 characters.');
	// Preserve the request hash of saves made before broker cash was available.
	const { tracked, ...legacy } = input.choices;
	const hash = hashOf(tracked ? input : { ...input, choices: legacy });
	return db.transaction(() => {
		const previous = db.query<{ request_hash: string }, [string]>('select request_hash from finance_scenarios where id = ?').get(input.id);
		if (previous && previous.request_hash !== hash) throw new RequestError(409, 'This save already exists with different inputs. Reload to review it.');
		if (!previous) {
			const snapshot = capture(current(), input);
			db.query('insert into finance_scenarios (id, saved_at, login, request_hash, snapshot) values (?, ?, ?, ?, ?)')
				.run(input.id, new Date().toISOString(), login, hash, JSON.stringify(snapshot));
		}
		return input.id;
	}).immediate();
}

export function setArchived(db: Database, login: string, value: unknown) {
	const { id, revision, archived } = parseVisibility(value);
	db.transaction(() => {
		if (!db.query('select 1 from finance_scenarios where id = ?').get(id)) throw new RequestError(404, 'Scenario not found.');
		const last = db.query<{ revision: number; archived: number }, [string]>(
			'select revision, archived from finance_scenario_events where scenario = ? order by revision desc limit 1'
		).get(id);
		if ((last?.revision ?? 0) !== revision) throw new RequestError(409, 'This scenario changed. Reload to review it.');
		if (!!last?.archived !== archived)
			db.query('insert into finance_scenario_events (scenario, archived, changed_at, login) values (?, ?, ?, ?)')
				.run(id, Number(archived), new Date().toISOString(), login);
	}).immediate();
}

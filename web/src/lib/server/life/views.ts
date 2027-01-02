/** What the pages of Life show. */
import type { Database } from 'bun:sqlite';
import { ZONE } from '#lib/overview-time.js';
import type { Box } from '#lib/life/layout.js';
import type { LifeCopy } from '#lib/life/offline.js';
import { localTime } from '#lib/trips/time.js';
import type { Project } from '../overview/notes.js';
import { openProjects } from '../projects/all.js';
import { priorities, recordTasks, taskPage } from '../overview/tasks.js';
import { formOf } from '../records/pages.js';
import { readAllShared, readShared, type SharedRecord } from '../records/store.js';
import { listScans } from '../rooms/store.js';
import { listTrips } from '../trips/service.js';
import { fundingTarget } from './funding.js';

const textOf = (value: unknown) => (typeof value === 'string' ? value : '');
const listOf = (value: unknown) => (Array.isArray(value) ? value.filter((v): v is string => typeof v === 'string') : []);
const isWhole = (value: unknown): value is number => typeof value === 'number';

function pinOf({ id, name, revision, fields }: SharedRecord) {
	const { x, y, width, height } = fields;
	const size = isWhole(width) && isWhole(height) && width > 0 && height > 0 ? { width, height } : null;
	const box: Box | null = size && isWhole(x) && isWhole(y) ? { x, y, ...size } : null;
	return { id, name, revision, area: textOf(fields.area), why: textOf(fields.why), picture: textOf(fields.picture), line: textOf(fields.line), url: textOf(fields.url), size, box };
}
export type Pin = ReturnType<typeof pinOf>;
export const pinsOf = (db: Database): Pin[] =>
	readAllShared(db, 'pins').toSorted((a, b) => Number(a.fields.order ?? 0) - Number(b.fields.order ?? 0)).map(pinOf);

const stepOf = ({ id, name, revision, fields }: SharedRecord) => ({ id, name, revision, href: taskPage(id), done: fields.status === 'done', doing: fields.status === 'doing', due: textOf(fields.due) });
export type Step = ReturnType<typeof stepOf>;

function goalOf({ id, name, revision, fields }: SharedRecord, pins: Pin[], tasks: SharedRecord[], rank: Map<string, number>) {
	const chosen = listOf(fields.pins);
	const picture = [textOf(fields.cover), ...chosen].map((one) => pins.find((pin) => pin.id === one)?.picture).find(Boolean) ?? '';
	const { ideas = [], steps = [] } = Object.groupBy(tasks.filter((task) => task.fields.goal === id && task.fields.status !== 'cancelled'), (task) => (task.fields.status === 'idea' ? 'ideas' : 'steps'));
	return {
		id, name, revision, picture,
		target: fundingTarget(fields),
		/** A deleted pin keeps its place for undo. */
		pinIds: chosen,
		cover: textOf(fields.cover),
		area: textOf(fields.area),
		links: listOf(fields.links),
		why: textOf(fields.why),
		doneWhen: textOf(fields.done_when),
		status: textOf(fields.status) || 'open',
		focus: fields.focus === 'yes',
		by: isWhole(fields.by) ? fields.by : null,
		/** The open ones first: the one in progress, then the order of the task page. The iPhone names the same next step. */
		steps: steps.map(stepOf).toSorted((a, b) => Number(a.done) - Number(b.done) || Number(b.doing) - Number(a.doing) || (rank.get(a.id) ?? 0) - (rank.get(b.id) ?? 0)),
		/** Not decided yet, so none of them is a step. */
		ideas: ideas.map(stepOf)
	};
}
export type Goal = ReturnType<typeof goalOf>;
export function goalsOf(db: Database, pins = pinsOf(db), now = Date.now()): Goal[] {
	const tasks = readAllShared(db, 'tasks');
	const rank = new Map(priorities(recordTasks(db), now).map(({ record }, i) => [record!.id, i]));
	return readAllShared(db, 'goals').map((goal) => goalOf(goal, pins, tasks, rank)).toSorted((a, b) => (a.by ?? 9999) - (b.by ?? 9999));
}

/** The most important one first. */
const byPriority = (projects: Project[]) => projects.toSorted((a, b) => (a.priority ?? 9) - (b.priority ?? 9));

/** One line for Home: the next step of the first goal in focus that has one, itself or in one of its projects. */
export function nextOfFocus(db: Database) {
	const projects = byPriority(openProjects(db, []).filter(({ status, next }) => status === 'active' && next));
	for (const { id, name, picture, focus, status, steps } of goalsOf(db)) {
		const step = steps[0];
		if (!focus || status !== 'open') continue;
		if (step && !step.done) return { id, name, picture, step: { name: step.name, href: step.href } };
		const project = projects.find(({ goal }) => goal === id);
		if (project) return { id, name, picture, step: { name: project.next, href: project.href } };
	}
	return null;
}

/** The picture and the name that the steps of a goal and the pages it links to share with it. The goals in focus come first. */
export function goalMarks(db: Database) {
	const steps: Record<string, { name: string; picture: string }> = {};
	const pictures: Record<string, string> = {};
	const projects = openProjects(db, []);
	for (const { id: goal, name, picture, links, steps: own, ideas } of goalsOf(db).filter(({ status }) => status === 'open').toSorted((a, b) => Number(b.focus) - Number(a.focus))) {
		for (const { id } of [...own, ...ideas]) steps[id] = { name, picture };
		if (picture) for (const href of [...projects.filter((one) => one.goal === goal).map((one) => one.href), ...links]) pictures[href] ??= picture;
	}
	return { steps, pictures };
}

/** What a device keeps for a time without a network: the open goals and their open steps. The funding target stays out. */
export const lifeCopy = (db: Database, now: number): LifeCopy => ({
	schema: 1,
	saved_at: now,
	goals: goalsOf(db).filter(({ status }) => status === 'open').map(({ id, name, picture, area, why, doneWhen, focus, by, steps }) => ({
		id, name, picture, area, why, done_when: doneWhen, focus, by, steps: steps.filter(({ done }) => !done).map((step) => step.name)
	}))
});

/** In December a year is nearly over, so its goals ask for an answer and a new goal gets the next one. */
export function yearsAt(now: number) {
	const [year, month] = localTime(now, ZONE).date.split('-').map(Number) as [number, number];
	return { ending: month === 12 ? year : year - 1, next: month === 12 ? year + 1 : year };
}
export type Years = ReturnType<typeof yearsAt>;
export const unanswered = (goals: Goal[], { ending }: Years) => goals.filter((goal) => goal.status === 'open' && goal.by !== null && goal.by <= ending);

/** Every area that a goal or a pin names, with a picture from the board. */
export function areasOf(goals: Goal[], pins: Pin[]) {
	const open = goals.filter((goal) => goal.status === 'open');
	return [...new Set([...open, ...pins].map(({ area }) => area).filter(Boolean))].sort((a, b) => a.localeCompare(b, 'en')).map((name) => ({
		name,
		goals: open.filter((goal) => goal.area === name).length,
		picture: pins.find((pin) => pin.area === name && pin.picture)?.picture ?? ''
	}));
}

/** A goal can point at these pages of the app. */
export const linkable = (db: Database, projects: Pick<Project, 'name' | 'href'>[]) => [
	{ title: 'Trips', pages: listTrips(db).map(({ id, title }) => ({ href: `/trips/${encodeURIComponent(id)}`, label: title })) },
	...(['events', 'places', 'items'] as const).map((kind) => ({
		title: { events: 'Events', places: 'Places', items: 'Gear' }[kind],
		pages: db.query<{ id: string; name: string }, []>(`select id, name from ${kind} order by name collate nocase`).all()
			.map(({ id, name }) => ({ href: '/' + (kind === 'items' ? 'gear' : kind) + '/' + encodeURIComponent(id), label: name }))
	})),
	{ title: 'Projects', pages: projects.map(({ name, href }) => ({ href, label: name })) },
	{ title: 'Rooms', pages: [...new Map(listScans(db).map(({ flat, stamp }) => [flat, { href: `/rooms/${encodeURIComponent(flat)}/${encodeURIComponent(stamp)}`, label: flat }])).values()] }
];

export function goalPage(db: Database, projects: Project[], id: string) {
	const record = readShared(db, 'goals', id);
	if (!record) return null;
	const pins = pinsOf(db);
	const goals = goalsOf(db, pins);
	const groups = linkable(db, projects);
	const pages = groups.flatMap((group) => group.pages);
	const areas = areasOf(goals, pins).map(({ name }) => name);
	const goal = goals.find((one) => one.id === id)!;
	return {
		record,
		goal,
		pins, groups, areas,
		links: goal.links.map((href) => ({ href, label: pages.find((page) => page.href === href)?.label ?? (URL.parse(href)?.hostname || decodeURI(href)) })),
		projects: byPriority(projects.filter((project) => project.goal === id)).map(({ name, href, next }) => ({ name, href, next })),
		focused: goals.filter((goal) => goal.focus && goal.status === 'open' && goal.id !== id),
		form: formOf('goals', record.fields, ['area', 'by', 'target_eur', 'why', 'done_when', 'status']).map((field) => (field.name === 'area' ? { ...field, suggest: areas } : field))
	};
}

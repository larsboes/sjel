/**
 * What the iPhone keeps on the device for its Today screen. It holds only what Home shows, from the same functions.
 * Each source has its own state, so one that is missing never makes the others look empty.
 */
import type { answerTo } from '#lib/server/answers/answers.js';
import { needsOwner, machine } from '#lib/queue/view.js';
import type { Report } from '#lib/queue/model.js';
import { parseTime, ZONE } from '#lib/overview-time.js';
import type { calendar } from '#lib/server/overview/calendar.js';
import type { health } from '#lib/server/overview/health.js';
import { priorities } from '#lib/server/overview/tasks.js';
import { security, type loadAll } from '#lib/server/overview/views.js';
import { isDate, localTime, moment } from '#lib/trips/time.js';
import { visibleEvents } from '../../calendar/selection.js';
import { needsOf, type Need } from '../../needs.js';

export const SCHEMA = 1;
/** The phone shows a few and the number of all. */
const LIMIT = 12;
/** Home hides the service states after the same time. */
const REPORT_AGE = 5 * 60_000;
const DAY = 86_400_000;

type State = 'ok' | 'old' | 'missing';
/** `at` is when the source was measured, in Unix milliseconds. `items` is null when nobody knows them, which is not an empty list. */
type Source<T> = { state: State; at: number | null; items: T[] | null };
const milliseconds = (seconds: number) => Math.round(seconds * 1000);
const missing = { state: 'missing', at: null, items: null } as const;

type Input = {
	now: number;
	snapshots: ReturnType<typeof loadAll>;
	answered: ReturnType<typeof answerTo>;
	queue: Report;
	health: ReturnType<typeof health>;
	/** Null when the reader did not answer in time. */
	calendar: Awaited<ReturnType<typeof calendar>> | null;
};

function events({ now, calendar }: Input) {
	const days = calendar?.days ?? [];
	const firstDay = days[0];
	if (!firstDay) return { ...missing, date: null, partial: false };
	const names = new Map(calendar!.calendars?.map(({ key, name }) => [key, name]));
	const seen = new Set<string>();
	const items: { title: string; start: number; end: number; all_day: boolean }[] = [];
	for (const day of days) {
		// An event from an earlier day starts with the day.
		const first = moment(day.date, '00:00', ZONE);
		for (const { title, when, from, until } of visibleEvents(day.events, names)) {
			const start = Math.max(from, first);
			const key = `${title}\0${from}\0${until}`;
			if (seen.has(key)) continue;
			seen.add(key);
			items.push({ title, start, end: until, all_day: when === 'All day' });
		}
	}
	return { state: 'ok' as State, at: now, date: firstDay.date, partial: calendar!.calendars?.some(({ available }) => !available) ?? false, items };
}

function tasks({ now, snapshots }: Input) {
	if (!snapshots.tasks) return { ...missing, count: null };
	const today = localTime(now, ZONE).date;
	const all = priorities(snapshots.tasks.tasks, now);
	return {
		state: (snapshots.freshness('tasks').state === 'ok' ? 'ok' : 'old') as State,
		at: parseTime(snapshots.tasks.generated),
		count: all.length,
		items: all.slice(0, LIMIT).map(({ title, project, href, due, doing }) => ({
			title, project, url: href, due: isDate(due) ? due : due && today, doing
		}))
	};
}

/** `problem` says why the Mac did not apply the answer of the owner. */
function line(need: Extract<Need, { kind: 'decision' | 'update' }>, problem?: string | null) {
	if (need.kind === 'decision') {
		const { title, target, why, urgent, answers, evidence } = need.decision;
		return {
			id: need.id, title, detail: [problem, !title.includes(target) && target, why].filter(Boolean).join(' · '), urgent,
			...(answers.length && { answers, evidence })
		};
	}
	const { fix } = need;
	return {
		id: need.id, title: `Update ${fix.package} to ${fix.latest}`,
		detail: [fix.severity, ...fix.projects.slice(0, 2)].filter(Boolean).join(' · '), urgent: fix.severity === 'critical'
	};
}

/** An answered decision needs nobody, so it is left out until the Mac reports a problem. */
function decisions({ snapshots, answered }: Input) {
	const source = snapshots.decisions;
	if (!source) return { ...missing, partial: false, count: null };
	const found = security(source);
	const all = needsOf(found, [], 0).flatMap((need) => {
		if (need.kind !== 'decision' && need.kind !== 'update') return [];
		const answer = need.kind === 'decision' ? answered(need.decision) : undefined;
		return answer && answer.problem === null ? [] : [line(need, answer?.problem)];
	});
	const times = Object.values(source.scope_times);
	return {
		state: (snapshots.freshness('decisions').state === 'ok' ? 'ok' : 'old') as State,
		at: times.length ? milliseconds(Math.min(...times)) : null,
		/** The scan did not cover everything, so a short list is not the whole one. */
		partial: !!found.gap,
		count: all.length,
		items: all.slice(0, LIMIT)
	};
}

/** An expired report of the broker gives only the time of the last contact. */
function fromQueue<T>({ queue }: Input, read: (report: NonNullable<NonNullable<Report>['queue']>, now: number) => T[]): Source<T> {
	if (!queue) return missing;
	const at = milliseconds(queue.updatedAt);
	return queue.queue ? { state: 'ok', at, items: read(queue.queue, queue.checkedAt) } : { state: 'old', at, items: null };
}

const jobs = (input: Input) =>
	fromQueue(input, ({ jobs }, now) =>
		needsOwner(jobs, now).slice(0, LIMIT).map(({ id, project, kind, reason, endedAt }) => ({
			id, title: `${project} ${kind}`, detail: reason, ended_at: endedAt === null ? null : milliseconds(endedAt)
		}))
	);

const nodes = (input: Input) =>
	fromQueue(input, ({ nodes, limits }, now) =>
		nodes.map((node) => {
			const { name, state, blocked, figures } = machine(node, limits, now);
			return { name, state, blocked, temperature: figures?.temperature ?? null, hot: !!figures && figures.heat !== 'normal' };
		})
	);

function services({ now, health }: Input) {
	const report = health?.report;
	const known = report && report.at <= now + 60_000;
	const fresh = known && now - report.at < REPORT_AGE;
	return {
		state: (fresh ? 'ok' : known ? 'old' : 'missing') as State,
		at: known ? report.at : null,
		failed: fresh ? report.failures : null,
		items: fresh ? report.services.map(({ name, state }) => ({ name, active: state === 'active' })) : null,
		backups: (health?.backups ?? []).map(({ label, stamp, days }) => {
			const at = stamp !== null && stamp <= now ? stamp : null;
			return { name: label, at, old: at === null || now - at > days * DAY };
		})
	};
}

function nightly({ snapshots }: Input): Source<string> | undefined {
	if (!snapshots.nightly) return undefined;
	const { state, at } = snapshots.freshness('nightly');
	return { state: state === 'ok' ? 'ok' : 'old', at, items: snapshots.nightly.failed };
}

export const today = (input: Input) => ({
	schema: SCHEMA,
	saved_at: input.now,
	calendar: events(input),
	tasks: tasks(input),
	decisions: decisions(input),
	jobs: jobs(input),
	nodes: nodes(input),
	services: services(input),
	nightly: nightly(input)
});

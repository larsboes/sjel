/** Turns the report of the broker into what the page says. Everything here is a pure function of the data and the time. */
import { counted } from '../ui/text.js';
import type { Job, Limits, Node, Queue } from './model.js';

/** A failed job older than this moves to the finished ones and leaves Home. */
const FAILED_FOR = 24 * 3600;
/** A sample older than this shows its age. */
const SAMPLE_AGE = 30;
const ACTIVE = new Set(['running', 'cancelling']);
const FAILED = new Set(['failed', 'timeout', 'interrupted']);
const DONE = new Set(['passed', 'cancelled', 'expired']);
const STATES: Record<string, string> = {
	queued: 'Waiting',
	running: 'Running',
	cancelling: 'Cancelling',
	passed: 'Passed',
	failed: 'Failed',
	interrupted: 'Interrupted',
	expired: 'Expired',
	cancelled: 'Cancelled',
	timeout: 'Timed out'
};
/** What a job waits for, after the name of the machine, and why a machine is blocked. */
const REASONS: Record<string, { job: string; machine: string }> = {
	busy: { job: 'is busy', machine: 'busy' },
	off: { job: 'does not answer', machine: 'no answer' },
	thermal: { job: 'is too warm', machine: 'too warm' },
	memory: { job: 'is low on memory', machine: 'low on memory' },
	game: { job: 'runs a game', machine: 'a game runs' },
	ci: { job: 'runs CI', machine: 'CI runs' },
	battery: { job: 'is on battery', machine: 'on battery' }
};
const known = <T>(table: Record<string, T>, key: string) => (Object.hasOwn(table, key) ? table[key] : undefined);

export const stateText = (state: string) => known(STATES, state) ?? state;
export const waitingText = ({ node, reason }: { node: string; reason: string }) => {
	const text = known(REASONS, reason);
	return text ? `${node} ${text.job}` : `${node}: ${reason}`;
};

export function duration(seconds: number): string {
	const minutes = Math.round(seconds / 60);
	if (minutes < 1) return 'less than 1 min';
	if (minutes < 60) return `${minutes} min`;
	const hours = Math.floor(minutes / 60);
	if (hours < 24) return minutes % 60 ? `${hours} h ${minutes % 60} min` : `${hours} h`;
	return counted(Math.floor(hours / 24), 'day');
}
/** For a live figure, so with seconds. */
export const ago = (seconds: number) =>
	seconds < 60 ? `${Math.max(0, Math.floor(seconds))} s ago` : `${duration(seconds)} ago`;
const inAbout = (seconds: number) => (seconds < 60 ? 'in less than 1 min' : `in about ${duration(seconds)}`);
const timeLeft = (seconds: number) => (seconds < 60 ? 'less than 1 min left' : `about ${duration(seconds)} left`);

export type Groups = { failed: Job[]; running: Job[]; waiting: Job[]; finished: Job[] };

/** An older input can pass later, so the time of the submission decides which job is newer. */
const age = (job: Job) => job.submittedAt ?? job.endedAt ?? 0;
const latest = (a: Job, b: Job) => (b.endedAt ?? age(b)) - (a.endedAt ?? age(a));

/** Tells whether a newer job of the same project and kind passed. */
function repairs(jobs: Job[]): (job: Job) => boolean {
	const passed = new Map<string, number>();
	const key = ({ project, kind }: Job) => JSON.stringify([project, kind]);
	for (const job of jobs)
		if (job.state === 'passed') passed.set(key(job), Math.max(age(job), passed.get(key(job)) ?? 0));
	return (job) => (passed.get(key(job)) ?? -1) > age(job);
}

/**
 * The failed jobs that Home shows, the newest first: they ended in the last `FAILED_FOR`, and nothing newer of the same
 * project and kind passed. Without an end, the submission counts. A job without any time would never leave Home, so it is not here.
 */
export function needsOwner(jobs: Job[], now: number): Job[] {
	const repaired = repairs(jobs);
	const recent = (time: number | null) => time !== null && now - time <= FAILED_FOR;
	return jobs.filter((job) => FAILED.has(job.state) && recent(job.endedAt ?? job.submittedAt) && !repaired(job)).sort(latest);
}

/** A failure stays on top until a newer job of the same project and kind passes. */
export function group(jobs: Job[], now: number): Groups {
	const groups: Groups = { failed: [], running: [], waiting: [], finished: [] };
	const repaired = repairs(jobs);
	for (const job of jobs) {
		if (job.state === 'queued') groups.waiting.push(job);
		else if (ACTIVE.has(job.state)) groups.running.push(job);
		else if (FAILED.has(job.state)) {
			const old = job.endedAt !== null && now - job.endedAt > FAILED_FOR;
			groups[old || repaired(job) ? 'finished' : 'failed'].push(job);
		} else if (DONE.has(job.state) || job.endedAt !== null) groups.finished.push(job);
		else groups.running.push(job);
	}
	groups.failed.sort(latest);
	groups.finished.sort(latest);
	const place = (job: Job) => job.position ?? Number.MAX_SAFE_INTEGER;
	groups.waiting.sort((a, b) => place(a) - place(b));
	return groups;
}

// Filter after grouping so a later success anywhere still resolves an earlier failure.
export function jobsOn(groups: Groups, machine: string): Groups {
	if (!machine) return groups;
	const here = (job: Job) => job.node === machine;
	return {
		failed: groups.failed,
		running: groups.running.filter(here),
		waiting: groups.waiting.filter((job) =>
			(job.node ?? job.estimate?.node) === machine ||
			(!job.node && !job.estimate && job.waiting.some((w) => w.node === machine))
		),
		finished: groups.finished.filter(here)
	};
}

/** The short text at the end of a row, and a second one that only a wide screen has room for. */
export function rowText(job: Job, now: number, machine = ''): { main: string; more: string } {
	const { state, estimate, startedAt, endedAt } = job;
	if (state === 'queued') {
		const why = job.waiting.find(({ node }) => node === (machine || estimate?.node)) ?? job.waiting[0];
		const main = why ? waitingText(why) : job.reason || 'Waiting';
		return { main, more: estimate ? `starts ${estimate.startAt > now ? inAbout(estimate.startAt - now) : 'about now'}` : '' };
	}
	const more = job.node ? `on ${job.node}` : '';
	if (state === 'running') {
		if (estimate && estimate.endAt > now) return { main: timeLeft(estimate.endAt - now), more };
		return { main: startedAt === null ? 'Running' : `for ${duration(Math.max(0, now - startedAt))}`, more };
	}
	return { main: endedAt === null ? stateText(state) : `${stateText(state)} ${ago(now - endedAt)}`, more };
}

/** A few short sentences for the top of the page. */
export function headline({ failed, running, waiting }: Groups, now: number): string {
	const said: string[] = [];
	if (failed.length) said.push(`${counted(failed.length, 'job')} failed.`);
	const runs = running.length ? `${counted(running.length, 'job')} ${running.length === 1 ? 'runs' : 'run'}` : '';
	const waits = waiting.length === 1 ? 'waits' : 'wait';
	if (runs) said.push(waiting.length ? `${runs} and ${waiting.length} ${waits}.` : `${runs}.`);
	else said.push(waiting.length ? `${counted(waiting.length, 'job')} ${waits}.` : 'Nothing runs or waits.');
	const starts = waiting.flatMap(({ estimate }) => (estimate ? [estimate.startAt] : []));
	const why = waiting[0]?.waiting[0];
	if (starts.length) {
		const next = Math.min(...starts) - now;
		said.push(`The next one starts ${next > 0 ? inAbout(next) : 'about now'}.`);
	} else if (why && known(REASONS, why.reason)) said.push(`First in line: ${waitingText(why)}.`);
	return said.join(' ');
}

/** Why the queue is not known. `lastContact` is undefined when nothing could be read. */
export const noLiveData = (now: number, lastContact: number | undefined) =>
	`no live data${lastContact === undefined ? '' : `, last contact ${ago(now - lastContact)}`}`;

/** For screen readers and the Projects page. It has no times, so it changes only when a job does. */
export function counts({ failed, running, waiting }: Groups): string {
	const parts = [
		failed.length && `${failed.length} failed`,
		running.length && `${running.length} running`,
		waiting.length && `${waiting.length} waiting`
	].filter(Boolean);
	return parts.join(', ') || 'Nothing runs or waits';
}

export type Heat = 'normal' | 'hold' | 'stop';
export type Machine = {
	name: string;
	state: 'on' | 'off' | 'unknown';
	stateText: string;
	/** Why it takes no new job. */
	blocked: string | null;
	/** What else runs on it, and the age of a late sample. */
	notes: string[];
	/** `null` when the machine does not answer or its last sample is old. A single missing figure is `null` too. */
	figures: { load: string | null; temperature: number | null; heat: Heat; freeGb: string | null } | null;
};

export function machine(node: Node, limits: Limits | null, now: number): Machine {
	const { name, load, threads, temperatureC, freeMemoryMb, blocked, sampledAt } = node;
	// The broker cannot tell a machine that is off from a broken link.
	if (node.state === 'off') return { name, state: 'off', stateText: 'No answer', blocked: null, notes: [], figures: null };
	const on = node.state === 'on';
	const age = sampledAt === null ? '' : `from ${ago(now - sampledAt)}`;
	if (sampledAt === null || now > node.freshUntil)
		return { name, state: 'unknown', stateText: 'Unknown', blocked: null, notes: [age ? `Last figures ${age}` : 'No figures'], figures: null };
	const notes: string[] = [];
	if (node.game && blocked !== 'game') notes.push('A game runs');
	if (node.ci && blocked !== 'ci') notes.push('CI runs');
	if (now - sampledAt > SAMPLE_AGE) notes.push(`Figures ${age}`);
	return {
		name,
		state: on ? 'on' : 'unknown',
		stateText: on ? 'On' : node.state === 'unknown' ? 'Unknown' : node.state,
		blocked: blocked && (known(REASONS, blocked)?.machine ?? blocked),
		notes,
		figures: {
			load: load === null ? null : threads ? `${Math.round((load / threads) * 100)}%` : load.toFixed(1),
			temperature: temperatureC === null ? null : Math.round(temperatureC),
			heat: temperatureC === null || !limits || temperatureC < limits.holdC ? 'normal' : temperatureC < limits.stopC ? 'hold' : 'stop',
			freeGb: freeMemoryMb === null ? null : (freeMemoryMb / 1024).toFixed(1)
		}
	};
}

/** Minutes of the time axis, and between two of its marks. */
const SCALES = [[15, 5], [30, 10], [60, 15], [120, 30], [240, 60], [480, 120], [1440, 360]] as const;
const MAX_BARS = 5;

/** `left` and `width` are percentages. A running job without an estimate has no width, because nobody knows its end. */
export type Bar = { id: string; label: string; waiting: boolean; left: number; width: number | null };
export type Timeline = { marks: { at: number; label: string }[]; lanes: Map<string, { bars: Bar[]; hidden: number }> };

/** A waiting job without an estimate has no bar. The list below has it. */
export function timeline({ nodes }: Queue, { running, waiting }: Groups, now: number): Timeline {
	const ends = [...running, ...waiting].flatMap(({ estimate }) => (estimate ? [(estimate.endAt - now) / 60] : []));
	const longest = Math.max(0, ...ends);
	const [length, step] = SCALES.find(([minutes]) => minutes >= longest) ?? SCALES.at(-1)!;
	const percent = (time: number) => Math.min(100, Math.max(0, ((time - now) / 60 / length) * 100));
	const lanes = new Map(
		nodes.map(({ name }) => {
			const bars = [
				...running.filter(({ node }) => node === name).map(({ id, project, estimate }): Bar => ({
					id,
					label: project,
					waiting: false,
					left: 0,
					width: estimate && estimate.endAt > now ? percent(estimate.endAt) : null
				})),
				...waiting
					.flatMap(({ id, project, estimate }) => (estimate?.node === name ? [{ id, project, estimate }] : []))
					.toSorted((a, b) => a.estimate.startAt - b.estimate.startAt)
					.map(({ id, project, estimate }): Bar => {
						const left = percent(estimate.startAt);
						return { id, label: project, waiting: true, left, width: percent(estimate.endAt) - left };
					})
			];
			return [name, { bars: bars.slice(0, MAX_BARS), hidden: Math.max(0, bars.length - MAX_BARS) }] as const;
		})
	);
	const marks: Timeline['marks'] = [];
	if (longest > 0)
		for (let minutes = 0; minutes < length; minutes += step)
			marks.push({ at: (minutes / length) * 100, label: minutes ? `+${duration(minutes * 60)}` : 'Now' });
	return { marks, lanes };
}

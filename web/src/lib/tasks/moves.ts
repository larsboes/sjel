/** The quick changes of a task, for one task, for several and for the sorting. SjelKit has the same ones in PlanMove. */
import { addDays } from '#lib/trips/time.js';

/** What a move has to know: the day it is due, and if it is in progress. */
export type Movable = { title: string; day: string | null; doing: boolean };
export type Values = Record<string, string>;
export type Move = {
	label: string;
	/** What the message says, such as `Now: “Paint”.` */
	done: string;
	values: (task: Movable, today: string) => Values;
};

/** `byNext` on the server puts a task into its list by these days. */
const WEEK = 7;
/** A day that is too early would keep the task in the list before. So it goes, and so does the work in progress. */
const into = (priority: string, from: number) => ({ day, doing }: Movable, today: string): Values => ({
	priority,
	...(doing && priority !== 'now' ? { status: 'open' } : {}),
	...(day && day < addDays(today, from) ? { due: '' } : {})
});
const state = (status: string) => (): Values => ({ status });

export const MOVES = {
	now: { label: 'Now', done: 'Now', values: () => ({ priority: 'now' }) },
	next: { label: 'Next', done: 'Next', values: into('soon', 1) },
	later: { label: 'Later', done: 'Later', values: into('later', WEEK + 1) },
	idea: { label: 'Idea', done: 'An idea again', values: state('idea') },
	done: { label: 'Done', done: 'Done', values: state('done') },
	cancel: { label: 'Cancel task', done: 'Cancelled', values: state('cancelled') }
} satisfies Record<string, Move>;

/** The days that a tap sets. */
export const DAYS = [
	{ label: 'Tomorrow', days: 1 },
	{ label: 'In a week', days: 7 },
	{ label: 'In a month', days: 30 }
];

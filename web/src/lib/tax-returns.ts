import { formatDay } from './finance-format.js';
import type { FinanceTaxReturn } from './server/overview/finance.js';

/** A year within this many days of its deadline is on the Finance overview. */
const SOON_DAYS = 60;

export const STATES: Record<string, string> = {
	check: 'To check',
	collecting: 'Collecting',
	ready: 'Ready to file',
	filed: 'Filed',
	assessed: 'Assessed'
};

export const DUTIES: Record<string, string> = {
	required: 'A return is required.',
	voluntary: 'A return is voluntary.',
	unknown: 'Not decided yet if a return is required.'
};

type Deadline = Pick<FinanceTaxReturn, 'duty' | 'due' | 'days_left' | 'filed_on' | 'state'>;

export function deadline({ duty, due, days_left, filed_on, state }: Deadline): string {
	if (!due || days_left == null) return filed_on ? `Filed ${formatDay(filed_on)}` : (STATES[state] ?? state);
	const day = formatDay(due);
	const date = days_left < 0 ? `was due ${day}` : days_left <= SOON_DAYS ? `due ${day}, ${days_left} days left` : `due ${day}`;
	return duty === 'unknown' ? `If required, ${date}` : date.charAt(0).toUpperCase() + date.slice(1);
}

export function needsAttention({ days_left }: Pick<FinanceTaxReturn, 'days_left'>): boolean {
	return days_left != null && days_left <= SOON_DAYS;
}

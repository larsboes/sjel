import type { FinanceSnapshot } from '#lib/server/overview/finance.js';

/** One thing that the investment plan still needs. The first four are questions that the page asks. */
export type Step = { key: 'loss' | 'goals' | 'money' | 'where' | 'save' | 'class' | 'band'; title: string; done: boolean };

export const QUESTIONS = [
	{ key: 'loss', title: 'The loss you accept' },
	{ key: 'goals', title: 'What the money is for' },
	{ key: 'money', title: 'Monthly amount and split' },
	{ key: 'where', title: 'Who holds it, and until when' }
] as const;

type Reports = Pick<FinanceSnapshot, 'policy' | 'rules' | 'allocation'>;

/** A file with an error in it is not the same as decisions that are still open. */
export const broken = (policy: FinanceSnapshot['policy']) => Boolean(policy && !policy.decided && policy.blockers.some((b) => !b.startsWith('Missing')));

/**
 * Every decision in the order to make them. `answered` counts the questions that the draft in this tab has answers for.
 * The Mac decides what is done. Without a report about a step, the step is left out instead of called open.
 */
export function planSteps({ policy, rules, allocation }: Reports, answered: number): Step[] {
	if (!policy) return [];
	const decided = policy.decided !== null;
	const asked = decided || broken(policy) ? QUESTIONS.length : answered;
	const unmapped = allocation?.unmapped_pct;
	return [
		...QUESTIONS.map((question, i) => ({ ...question, done: i < asked })),
		{ key: 'save', title: 'Save the plan on the Mac', done: decided },
		...(unmapped == null ? [] : [{ key: 'class' as const, title: 'A class for each security', done: Number(unmapped) === 0 }]),
		...(rules ? [{ key: 'band' as const, title: 'How far a class may move', done: !rules.not_set.some((item) => item.key === 'band_pp') }] : [])
	];
}

/** What the page cannot show yet, from the reports and not from the steps. */
export function waiting({ policy, rules, month }: Reports & Pick<FinanceSnapshot, 'month'>): string[] {
	const open = (key: string) => rules?.not_set.some((item) => item.key === key);
	return [
		...(month && !month.amounts ? ['this month’s amounts'] : []),
		...(policy && !policy.decided ? ['the warning for a fall that costs too much'] : []),
		...(open('targets') || open('band_pp') ? ['the check of your mix'] : []),
		...(open('review_by') ? ['your review date'] : [])
	];
}

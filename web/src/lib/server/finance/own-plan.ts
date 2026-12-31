import { formatDay } from '#lib/finance-format.js';
import type { FinanceMonth, FinanceRules, FinanceSales, FinanceSnapshot } from '../overview/finance.js';
import type { Freshness } from '../overview/views.js';

type Checked = FinanceRules['rules'][number];
export type RuleState = 'reached' | 'near' | 'unknown' | 'ok';
export type Rule = Omit<Checked, 'state'> & { state: RuleState };
export type Rules = Omit<FinanceRules, 'rules'> & { rules: Rule[] };

const STATES: readonly string[] = ['reached', 'near', 'unknown', 'ok'] satisfies RuleState[];

/**
 * The three reports about the owner's own plan. The Mac judges the age of its sources, and this judges the age of the
 * copy: in an old one each rule is open and no amount shows. A report that the snapshot does not have is null.
 */
export function ownPlan(
	finance: Pick<FinanceSnapshot, 'rules' | 'month' | 'sales'> | null,
	age: Pick<Freshness, 'state'>
): { rules: Rules | null; month: FinanceMonth | null; sales: FinanceSales | null } {
	const { rules = null, month = null, sales = null } = finance ?? {};
	const old = (day: string) => (age.state === 'ok' ? null : `These figures are from ${formatDay(day)}.`);
	return {
		rules: rules && {
			...rules,
			rules: rules.rules.map((rule) => {
				const note = old(rules.as_of);
				// A state that this version does not know is no reason to call a rule fine.
				const state = note || !STATES.includes(rule.state) ? 'unknown' : (rule.state as RuleState);
				return { ...rule, state, note: note ?? rule.note, since: state === 'unknown' ? null : rule.since };
			})
		},
		month: month && (old(month.as_of) && month.amounts ? { ...month, amounts: null, gaps: [old(month.as_of)!] } : month),
		sales: sales && (old(sales.as_of) && !sales.problem ? { ...sales, positions: [], problem: old(sales.as_of) } : sales)
	};
}

/** The draft of the investment policy. The file format belongs to `finance policy-check`. */
export type Draft = {
	loss: number | null;
	goals: { name: string; needed_by: string; amount: number | null }[];
	living: number | null;
	months: number | null;
	reserve: number | null;
	upcoming: number | null;
	monthly: number | null;
	targets: { name: string; weight: number | null }[];
	custodians: string[];
	review_by: string;
};

export function emptyDraft(custodians: string[], reserve: number | null, reviewBy: string): Draft {
	return {
		loss: null,
		goals: [{ name: '', needed_by: '', amount: null }],
		living: null,
		months: null,
		reserve,
		upcoming: 0,
		monthly: null,
		targets: [
			{ name: 'equity', weight: null },
			{ name: 'bonds', weight: null }
		],
		custodians: custodians.length ? custodians : [''],
		review_by: reviewBy
	};
}

/** In hundredths, because 33.3 + 33.3 + 33.4 is not 100 in binary. */
export function weightSum(targets: Draft['targets']): number {
	return targets.reduce((sum, t) => sum + Math.round((t.weight ?? 0) * 100), 0) / 100;
}

/** A JSON string is also a valid TOML string, except for the DEL character. */
const quoted = (text: string) => JSON.stringify(text.trim()).replaceAll('\u007f', '\\u007f');
const amount = (value: number | null) => String(Math.round((value ?? 0) * 100) / 100);

export function policyToml(draft: Draft): string {
	const lines = [
		`tolerable_loss_eur = ${amount(draft.loss)}`,
		`custodians = [${draft.custodians.filter((c) => c.trim()).map(quoted).join(', ')}]`,
		`review_by = ${draft.review_by}`,
		'currency = "EUR"',
		`cash_reserve = ${amount(draft.reserve)}`,
		`monthly_living_expenses = ${amount(draft.living)}`,
		`target_reserve_months = ${Math.round(draft.months ?? 0)}`,
		`upcoming_expenses = ${amount(draft.upcoming)}`,
		`monthly_contribution = ${amount(draft.monthly)}`,
		'',
		'[targets]',
		...draft.targets.map((t) => `${quoted(t.name)} = ${amount(t.weight)}`)
	];
	for (const goal of draft.goals) {
		lines.push('', '[[goals]]', `name = ${quoted(goal.name)}`, `needed_by = ${goal.needed_by}`);
		if (goal.amount !== null) lines.push(`amount_eur = ${amount(goal.amount)}`);
	}
	return `${lines.join('\n')}\n`;
}

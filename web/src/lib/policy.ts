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

/** Why the split cannot be used yet, or an empty text. */
export function splitProblem(targets: Draft['targets']): string {
	if (new Set(targets.map((t) => t.name.trim().toLowerCase())).size < targets.length) return 'Two parts have the same name.';
	const sum = weightSum(targets);
	return sum === 100 ? '' : `The parts add up to ${sum}%. They need 100%.`;
}

/** How many of the four questions have a complete answer, counted from the first one. `from` is the first day that a date can be. */
export function answeredIn(draft: Draft, from: string): number {
	const least = (value: number | null | undefined, min: number, max = Infinity) => value != null && value >= min && value <= max;
	const complete = [
		least(draft.loss, 1),
		draft.goals.length > 0 && draft.goals.every((g) => g.name.trim() && g.needed_by >= from && (g.amount == null || g.amount >= 0)),
		least(draft.living, 0.01) && least(draft.months, 0, 60) && [draft.reserve, draft.upcoming, draft.monthly].every((value) => least(value, 0)) &&
			draft.targets.every((t) => t.name.trim() && least(t.weight, 0, 100)) && !splitProblem(draft.targets),
		draft.custodians.length > 0 && draft.custodians.every((c) => c.trim()) && draft.review_by >= from
	];
	const open = complete.findIndex((answer) => !answer);
	return open < 0 ? complete.length : open;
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

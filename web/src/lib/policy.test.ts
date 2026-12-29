import { expect, test } from 'bun:test';
import { join } from 'node:path';
import { emptyDraft, policyToml, weightSum } from './policy.js';

/** After a change of the example, `finance/finance policy-check web/test/policy-example.toml` must accept it. */
test('writes the file that the finance tool reads', async () => {
	const draft = {
		...emptyDraft(['Example "Bank"', ' '], 7000, '2099-12-31'),
		loss: 3000.5,
		living: 1200,
		months: 6,
		monthly: 1000,
		goals: [
			{ name: 'A house', needed_by: '2099-01-01', amount: 20000 },
			{ name: 'Later', needed_by: '2099-06-01', amount: null }
		],
		targets: [
			{ name: 'equity', weight: 33.3 },
			{ name: 'world bonds', weight: 66.7 }
		]
	};
	expect(policyToml(draft)).toBe(await Bun.file(join(import.meta.dir, '../../test/policy-example.toml')).text());
	expect(Bun.TOML.parse(policyToml(draft))).toMatchObject({ custodians: ['Example "Bank"'], targets: { 'world bonds': 66.7 } });
});

test('adds weights without rounding errors', () => {
	const targets = [33.3, 33.3, 33.4, null].map((weight) => ({ name: 'x', weight }));
	expect(weightSum(targets)).toBe(100);
});

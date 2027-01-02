/** Invented figures for the unit test and the demo. */
const opening = {
	deposits: 3000000, withdrawals: 0, moved_in: 0, moved_out: 0,
	trades: -2900000, dividends: 0, interest: 0, fees: 0, taxes: 0, other: 0
};
const movement = {
	...opening, deposits: 70000, withdrawals: 20000, trades: -50000,
	dividends: 5000, interest: 1000, taxes: -1500, fees: -500
};
const first = {
	...opening, day: '2026-11-28', series: 'example', since: '2026-11-01', cash: 100000, securities: 3400000,
	gain: 500000, pairs: 0, unresolved: 0, continuous: false
};

export const sample = {
	broker_returns: {
		account: 'broker-a', ready: true, rejected_days: [],
		portfolio: [
			{ day: '2026-11-06', broker: 3287000 },
			{ day: '2026-11-13', broker: 3300000 },
			{ day: '2026-11-28', broker: 3495000 }
		],
		daily: { day: '2026-12-28', stage: 'prices', state: 'saved' },
		statements: { count: 6, latest: '2026-12-02', state: 'saved', checked: '2026-12-28', attempt: '2026-12-28' },
		reconciliation: {
			through: '2026-11-28', reviewed: '2026-12-12', posted: 3000000, implied: 2999750,
			changes: [
				{ day: '2026-11-06', change: 300, gap: 300, taxes: 350, refunds: 50, interest: 0, remaining: 0, reviewed: true, transfer: false },
				{ day: '2026-11-13', change: 75, gap: 375, taxes: 0, refunds: 0, interest: 75, remaining: 0, reviewed: true, transfer: false },
				{ day: '2026-11-28', change: -125, gap: 250, taxes: 0, refunds: 0, interest: 0, remaining: -125, reviewed: true, transfer: true }
			]
		},
		estimates: {
			instruments: 2, priced: 2, missing_months: [],
			values: [
				{ day: '2026-11-06', cash: 100000, securities: 3190000, verified_adjustments: [{ factor: 2, extra: 55000 }] },
				{ day: '2026-11-13', cash: 100000, securities: 3160000 },
				{ day: '2026-11-20', cash: 100000, securities: 3300000 }
			]
		},
		points: [first, {
			...first, ...movement, day: '2026-12-28', continuous: true,
			deposits: 3070000, trades: -2950000, cash: 104000, securities: 3500000, gain: 554000
		}],
		books: [{ source: 'Scalable broker', months: [
			{ month: '2026-11', ...opening }, { month: '2026-12', ...movement }
		] }]
	},
	schema_version: 1,
	generated: '2026-12-29T01:00:00Z',
	net_worth: {
		as_of: '2026-12-28',
		complete: true,
		total_eur: '42000.00',
		assets_eur: '43000.00',
		debts_eur: '-1000.00',
		by_kind: [
			{ kind: 'cash', total_eur: '8000.00', share_pct: '19.0' },
			{ kind: 'securities', total_eur: '35000.00', share_pct: '81.0' }
		],
		accounts: [
			{
				id: 'broker-a',
				name: 'Example Broker',
				kind: 'securities',
				value_eur: '35000.00',
				as_of: '2026-12-28',
				days_old: 0,
				source: 'snapshot',
				stale: false,
				institution: 'Example Bank'
			}
		],
		gaps: [],
		companies: [
			{ name: 'Northwind Corp', value_eur: '15000.00', share_pct: '42.9', gain_eur: '2500.00', positions: 1 },
			{ name: 'Harbor ETF', value_eur: '20000.00', share_pct: '57.1', gain_eur: '3000.00', positions: 1 }
		],
		positions: [
			{ name: 'Northwind Share', isin: 'US0000000001', account: 'broker-a', company: 'Northwind Corp', value_eur: '15000.00', gain_eur: '2500.00', share_pct: '42.9' },
			{ name: 'Harbor World ETF', isin: 'IE0000000002', account: 'broker-a', company: 'Harbor ETF', value_eur: '20000.00', gain_eur: '3000.00', share_pct: '57.1' }
		],
		securities: { as_of: '2026-12-28', value_eur: '35000.00', cost_eur: '29500.00', accounts: ['broker-a'], missing: ['Old depot'] }
	},
	policy: {
		ready: false,
		blockers: ['Missing decision: goals.', 'Missing decision: tolerable_loss_eur.', 'Missing decision: custodians.', 'Missing decision: review_by.', 'Missing policy fields: targets'],
		decided: null
	},
	risk: {
		as_of: '2026-12-28',
		complete: true,
		securities_eur: '35000.00',
		net_worth_eur: '42000.00',
		effective_holdings: '1.9',
		companies: [
			{ name: 'Northwind Corp', value_eur: '15000.00', share_pct: '42.9', exposure_eur: '21000.00', exposure_pct: '60.0', fund: false },
			{ name: 'Harbor ETF', value_eur: '20000.00', share_pct: '57.1', exposure_eur: '20000.00', exposure_pct: '57.1', fund: true }
		],
		derivatives: [],
		crashes: [
			{ fall_pct: '20', securities_after_eur: '26800.00', loss_eur: '8200.00', loss_pct: '19.5', net_worth_after_eur: '33800.00', knocked_out: [] },
			{ fall_pct: '40', securities_after_eur: '18600.00', loss_eur: '16400.00', loss_pct: '39.0', net_worth_after_eur: '25600.00', knocked_out: [] },
			{ fall_pct: '60', securities_after_eur: '10400.00', loss_eur: '24600.00', loss_pct: '58.6', net_worth_after_eur: '17400.00', knocked_out: [] }
		],
		single_falls: [],
		gaps: []
	},
	guide: {
		as_of: '2026-12-28',
		limit_pct: '25',
		money: {
			reserve: { account: 'Savings', target_eur: '10000.00', have_eur: '8000.00', missing_eur: '2000.00' },
			keep: null,
			liquid_eur: '8000.00',
			bills_eur: '1000.00',
			bills_exceed_keep: false,
			free_eur: '0.00'
		},
		over_limit: [{ company: 'Northwind Corp', exposure_pct: '60.0' }],
		positions: [
			{
				name: 'Northwind Share',
				company: 'Northwind Corp',
				isin: 'US0000000001',
				certificate: false,
				quantity: '100',
				unit_eur: '150.00',
				value_eur: '15000.00',
				cost_eur: '12500.00',
				gain_eur: '2500.00',
				exposure_pct: '60.0',
				over_limit_eur: '12250.00',
				after_steps_pct: '25.0',
				chart: {
					name: 'Northwind Corp',
					price_eur: '150.00',
					price_at: '2026-12-28',
					high_eur: '160.00',
					low_eur: '110.00',
					below_high_pct: '6.3',
					averages: [{ weeks: 20, eur: '140.00' }],
					average_weeks: 20,
					knock_out_eur: null,
					weeks: [{ start: '2026-12-21', low_eur: '148.00', high_eur: '152.00', close_eur: '150.00', average_eur: '140.00' }],
					months: [{ start: '2026-01-01', low_eur: '110.00', high_eur: '120.00', close_eur: '115.00', average_eur: null }]
				},
				trades: [{ date: '2026-01-05', side: 'buy', quantity: '100', price_eur: '125.00' }],
				steps: [
					{
						when: 'above',
						price_eur: '145.00',
						away_pct: '-3.3',
						quantity: '20',
						unit_eur: '145.00',
						proceeds_eur: '2900.00',
						gain_eur: '400.00',
						state: 'proposed',
						reached: true,
						note: null
					}
				]
			}
		],
		gaps: []
	},
	tax_year: null,
	tax_returns: null,
	plan: null,
	overview: null
};

const rule = { value: null, limit: null, company: null, since: null, since_or_earlier: false, note: null };
const step = (share_pct: number, proceeds: number, gain: number, tax: string, left: string, after: [string, string]) => ({
	share_pct, proceeds_eur: `${proceeds}.00`, gain_eur: `${gain}.00`, tax_eur: tax, after_tax_eur: (proceeds - Number(tax)).toFixed(2), order_left_eur: left,
	mix: [
		{ name: 'shares', actual_pct: '42.9', after_pct: after[0], target_pct: '20.0' },
		{ name: 'funds', actual_pct: '57.1', after_pct: after[1], target_pct: '80.0' }
	]
});
const shares = (known_pct: string, ...rows: [string, string][]) => ({ known_pct, rows: rows.map(([name, exposure_pct]) => ({ name, exposure_pct })) });
const mixes = (...rows: [number, (string | null)[], string | null, string | null, string | null][]) =>
	rows.map(([share_pct, crashes, year_pct, swing_pct, worst_pct]) => ({ share_pct, crashes, year_pct, swing_pct, worst_pct }));
const themes = {
	as_of: '2026-12-28', model: 'Past prices, not a forecast. Dividends are in, taxes and trading costs are not.', years: 10,
	base: { name: 'World shares', crashes: ['-50.0', '-30.0', '-20.0'], year_pct: '10.0', swing_pct: '14.0', worst_pct: '-25.0' },
	crashes: [
		{ name: '2007–09', from: '2007-06-01', to: '2009-03-09' }, { name: '2020', from: '2020-02-19', to: '2020-03-23' }, { name: '2025', from: '2025-02-19', to: '2025-04-08' }
	],
	themes: [
		{
			key: 'shipping', name: 'Shipping', stand_in: 'A fund on ships', sector: 'shipping', region: null, since: '2001-09-10',
			crashes: ['-60.0', '-40.0', '-10.0'], correlation: '0.60', year_pct: '12.0', swing_pct: '30.0', worst_pct: '-60.0',
			mixes: mixes([5, ['-50.5', '-30.5', '-19.5'], '10.1', '14.2', '-25.8'], [10, ['-51.0', '-31.0', '-19.0'], '10.3', '14.5', '-26.5'], [20, ['-52.0', '-32.0', '-18.0'], '10.5', '15.3', '-28.0'])
		},
		{
			key: 'gold', name: 'Gold', stand_in: 'A fund that holds gold', sector: 'gold', region: null, since: '2004-11-18',
			crashes: ['20.0', '-2.0', '4.0'], correlation: '-0.05', year_pct: '8.0', swing_pct: '15.0', worst_pct: '-18.0',
			mixes: mixes([5, ['-46.5', '-28.6', '-18.8'], '9.9', '13.3', '-23.6'], [10, ['-43.0', '-27.2', '-17.6'], '9.8', '12.7', '-22.1'], [20, ['-36.0', '-24.4', '-15.2'], '9.6', '11.6', '-19.0'])
		},
		{
			key: 'parks', name: 'Wind and solar parks', stand_in: 'Four listed trusts, equal parts', sector: 'energy parks', region: null, since: '2019-03-27',
			crashes: [null, '-28.0', '-6.0'], correlation: '0.35', year_pct: null, swing_pct: null, worst_pct: null,
			mixes: mixes([5, [null, '-29.9', '-19.3'], null, null, null], [10, [null, '-29.8', '-18.6'], null, null, null], [20, [null, '-29.6', '-17.2'], null, null, null])
		}
	],
	gaps: []
};
/** The parts that a snapshot from before 2027 does not have. Also invented. */
export const own = {
	themes,
	allocation: {
		as_of: '2026-12-28', securities_eur: '35000.00', unmapped_pct: '0.0', drift_pp: null,
		// Without a class, the questions of the plan propose their own names.
		classes: [] as { name: string; target_pct: string; actual_pct: string; drift_pp: string }[],
		cost: { known_pct: '57.1', known_annual_eur: '40.00', weighted_pct: null },
		depends: {
			sector: shares('48.8', ['shipping', '57.1']),
			region: shares('100.0', ['united states', '60.0'], ['world', '57.1']),
			currency: shares('100.0', ['USD', '60.0'], ['mixed', '57.1'])
		}
	},
	rules: {
		as_of: '2026-12-28',
		rules: [
			{ ...rule, kind: 'step', state: 'reached', rule: 'Northwind Corp at or above {limit}', unit: 'eur', value: '150.00', limit: '145.00', company: 'Northwind Corp', since: '2026-12-14' },
			{ ...rule, kind: 'reserve', state: 'reached', rule: 'At least {limit} in reserve, in Savings', unit: 'eur', value: '8000.00', limit: '10000.00' },
			{ ...rule, kind: 'company', state: 'reached', rule: 'Northwind Corp at most {limit} of your securities', unit: 'pct', value: '60.0', limit: '25', company: 'Northwind Corp' },
			{ ...rule, kind: 'order', state: 'unknown', rule: 'Example Broker: income in 2026 within the exemption order', unit: 'eur', note: 'No tax entry for 2026.' },
			{ ...rule, kind: 'order', state: 'ok', rule: 'Example Bank: income in 2026 within the exemption order of {limit}', unit: 'eur', value: '300.00', limit: '800.00' }
		],
		not_set: [
			{ key: 'targets', text: 'How to split your securities between classes', where: 'policy.toml, [targets]' },
			{ key: 'band_pp', text: 'How far a class may move away from its target', where: 'guide.toml, band_pp' },
			{ key: 'review_by', text: 'When to look at the plan again', where: 'policy.toml, review_by' }
		]
	},
	month: {
		as_of: '2026-12-28',
		missing: [
			{ key: 'tolerable_loss_eur', text: 'How much loss you accept, in euros' },
			{ key: 'targets', text: 'How to split your securities between classes' },
			{ key: 'review_by', text: 'When to look at the plan again' }
		],
		problems: [], gaps: [], amounts: null, unchecked: ['The holdings are not compared with a statement.'], model: 'Arithmetic of your own plan, not advice.'
	},
	sales: {
		as_of: '2026-12-28', problem: null, model: 'An estimate at the last known price. It ignores fees.',
		positions: [
			{ name: 'Northwind Share', problem: null, notes: [], steps: [
				step(25, 3750, 1000, '131.88', '0.00', ['36.0', '64.0']), step(50, 7500, 1700, '316.50', '0.00', ['27.3', '72.7']), step(100, 15000, 2500, '527.50', '0.00', ['0.0', '100.0'])
			] },
			{ name: 'Harbor World ETF', problem: 'The cost of the holding is unknown.', notes: [], steps: [] }
		]
	}
};

/** The same after the owner decided on a plan. */
export const planned = {
	allocation: {
		...own.allocation, drift_pp: '22.9',
		classes: [{ name: 'shares', target_pct: '20.0', actual_pct: '42.9', drift_pp: '22.9' }, { name: 'funds', target_pct: '80.0', actual_pct: '57.1', drift_pp: '-22.9' }]
	},
	policy: {
		ready: true, blockers: [],
		decided: {
			tolerable_loss_eur: '9000.00', review_by: '2027-12-31', reserve_eur: '9000.00', monthly_eur: '500.00',
			targets: [{ name: 'shares', weight_pct: '20.0' }, { name: 'funds', weight_pct: '80.0' }],
			goals: [{ name: 'An invented house', needed_by: '2045-01-01', amount_eur: null }]
		}
	},
	rules: {
		...own.rules,
		rules: [
			...own.rules.rules.slice(0, 3),
			{ ...rule, kind: 'band', state: 'reached', rule: 'Shares at most {limit} away from your target of 20%', unit: 'pp', value: '+22.9', limit: '5' },
			...own.rules.rules.slice(3),
			{ ...rule, kind: 'review', state: 'ok', rule: 'Look at the plan again by {limit}', unit: 'date', limit: '2027-12-31' }
		],
		not_set: []
	},
	month: {
		...own.month, missing: [],
		amounts: {
			monthly_eur: '500.00', to_reserve_eur: '100.00', to_invest_eur: '400.00', fees_eur: '0.00', unspent_eur: '0.00', drift_before_pp: '22.90', drift_after_pp: '22.39',
			classes: [
				{ name: 'shares', amount_eur: '0.00', actual_pct: '42.9', after_pct: '42.4', target_pct: '20.0' },
				{ name: 'funds', amount_eur: '400.00', actual_pct: '57.1', after_pct: '57.6', target_pct: '80.0' }
			]
		}
	}
};

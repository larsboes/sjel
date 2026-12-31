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

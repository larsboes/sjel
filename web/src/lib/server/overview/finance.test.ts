import { describe, expect, test } from 'bun:test';
import { finance, mergeHoldings } from './finance.js';

describe('finance snapshot schema & mergeHoldings', () => {
	const sample = {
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
			]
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
			crashes: [],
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
		plan: null,
		overview: null
	};

	test('validates snapshot with nullable sub-feeds', () => {
		const parsed = finance(sample, '');
		expect(parsed.schema_version).toBe(1);
		expect(parsed.tax_year).toBeNull();
		expect(parsed.net_worth?.accounts[0]?.name).toBe('Example Broker');
	});

	test('deduplicates companies, positions, and guide steps into one sorted list', () => {
		const parsed = finance(sample, '');
		const holdings = mergeHoldings(parsed);
		expect(holdings).toHaveLength(2);
		expect(holdings[0]?.name).toBe('Northwind Corp');
		expect(holdings[0]?.leveragedExtra).toBe(6000);
		expect(holdings[0]?.reachedSteps).toBe(1);
		expect(holdings[0]?.overLimit).toBe(true);
		expect(holdings[0]?.positions).toHaveLength(1);
		expect(holdings[0]?.positions[0]?.accountName).toBe('Example Broker');
		expect(holdings[0]?.guides).toHaveLength(1);
		expect(holdings[1]?.name).toBe('Harbor ETF');
		expect(holdings[1]?.fund).toBe(true);
	});
});

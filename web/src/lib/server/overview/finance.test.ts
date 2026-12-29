import { describe, expect, test } from 'bun:test';
import { sample } from '../../../../test/finance-sample.js';
import { finance, mergeHoldings } from './finance.js';

describe('finance snapshot schema & mergeHoldings', () => {
	test('validates snapshot with nullable sub-feeds', () => {
		const parsed = finance(sample, '');
		expect(parsed.schema_version).toBe(1);
		expect(parsed.tax_year).toBeNull();
		expect(parsed.net_worth?.accounts[0]?.name).toBe('Example Broker');
	});

	test('keeps a company limit breach even without positions or price steps', () => {
		const { guide } = finance(sample, '');
		const holdings = mergeHoldings({ risk: null, net_worth: null, guide: { ...guide!, positions: [] } });
		expect(holdings).toMatchObject([{ name: 'Northwind Corp', exposurePct: '60.0', overLimit: true, reachedSteps: 0 }]);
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

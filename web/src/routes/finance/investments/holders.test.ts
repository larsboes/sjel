import { expect, test } from 'bun:test';
import { contentOf } from '#lib/finance-ideas.js';
import { finance, mergeHoldings } from '#lib/server/overview/finance.js';
import { own, sample } from '../../../../test/finance-sample.js';
import { factsOf, holders, holdingId, ideasOf, rowOf, themeOf } from './holders.js';

const snapshot = finance({ ...sample, ...own }, '');
const holdings = mergeHoldings(snapshot);
const depends = snapshot.allocation!.depends!;
const at = (name: string) => holdings.findIndex((h) => h.name === name);

test('a sector names the holdings behind it, and a holding its sector', () => {
	expect(holders(depends.sector.rows[0]!.isins, holdings)).toEqual([{ name: 'Harbor ETF', pct: '57.1', href: '#holding-harbor-etf' }]);
	expect(factsOf(holdings[at('Harbor ETF')]!, depends).map((f) => f.name)).toEqual(['shipping', 'world', 'mixed']);
	expect(factsOf(holdings[at('Northwind Corp')]!, null)).toEqual([]);
});

test('a company that only partly belongs to a sector shows no share', () => {
	const fund = holdings[at('Harbor ETF')]!;
	const both = { ...fund, positions: [...fund.positions, { ...fund.positions[0]!, isin: 'XX0000000003' }] };
	expect(holders(['XX0000000003'], [both])[0]!.pct).toBeNull();
});

test('the address of a holding has only letters and numbers', () => {
	expect(holdingId('Kaffee & Söhne (Ltd.)')).toBe('holding-kaffee-söhne-ltd');
});

test('a holding and a theme find each other', () => {
	expect(themeOf(holdings[at('Harbor ETF')]!, depends, snapshot.themes)?.key).toBe('shipping');
	expect(themeOf(holdings[at('Northwind Corp')]!, depends, snapshot.themes)).toBeUndefined();
	const [shipping, gold] = snapshot.themes!.themes;
	expect(rowOf(shipping, depends)?.exposure_pct).toBe('57.1');
	expect(rowOf(gold, depends)).toBeUndefined();
	const idea = { id: 'a', revision: 1, savedAt: '', ...contentOf(null), name: 'More ships' };
	const ideas = [{ ...idea, theme: 'shipping' }, { ...idea, theme: 'gold' }, idea];
	expect(ideasOf(holdings[at('Harbor ETF')]!, ideas, snapshot.themes, depends)).toEqual([ideas[0]!]);
	expect(ideasOf(holdings[at('Northwind Corp')]!, ideas, snapshot.themes, depends)).toEqual([]);
});

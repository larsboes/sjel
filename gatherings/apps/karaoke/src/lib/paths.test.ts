import { describe, expect, it } from 'vitest';
import { safeNext } from './paths';

describe('safeNext', () => {
	it('keeps a same-site path', () => {
		expect(safeNext('/play/katzen')).toBe('/play/katzen');
		expect(safeNext('/d/katzen?x=1')).toBe('/d/katzen?x=1');
	});

	it('refuses another host, a scheme and a protocol-relative path', () => {
		expect(safeNext('https://evil.example')).toBe('/');
		expect(safeNext('//evil.example/x')).toBe('/');
		expect(safeNext('javascript:alert(1)')).toBe('/');
	});

	it('falls back when there is no next at all', () => {
		expect(safeNext(null)).toBe('/');
		expect(safeNext('')).toBe('/');
		expect(safeNext(null, '/d/katzen')).toBe('/d/katzen');
	});
});

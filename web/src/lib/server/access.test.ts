import { expect, test } from 'bun:test';
import { checkAccess, parseNames } from './access.js';

const allowed = {
	admins: parseNames(' Me@example.com, ,second@example.com'),
	devices: parseNames('100.64.0.1, FD7A::1')
};
const DEVICE = { 'X-Forwarded-For': '100.64.0.1' };
const request = (method: string, headers: Record<string, string>) =>
	new Request('http://sjel/', { method, headers: { ...DEVICE, ...headers } });
const login = { 'Tailscale-User-Login': 'me@example.com' };

test('an admin reads, whatever the case of the login', () => {
	expect(checkAccess(request('GET', login), allowed)).toEqual({ login: 'me@example.com' });
	expect(
		checkAccess(request('GET', { 'Tailscale-User-Login': 'ME@example.com' }), allowed)
	).toEqual({ login: 'me@example.com' });
});

test('a missing, empty, unknown or doubled login is refused', () => {
	const doubled = new Request('http://sjel/', {
		headers: [
			['X-Forwarded-For', '100.64.0.1'],
			['Tailscale-User-Login', 'me@example.com'],
			['Tailscale-User-Login', 'other@example.com']
		]
	});
	for (const bad of [
		request('GET', {}),
		request('GET', { 'Tailscale-User-Login': ' ' }),
		request('GET', { 'Tailscale-User-Login': 'other@example.com' }),
		doubled
	])
		expect(checkAccess(bad, allowed)).toHaveProperty('refused');
});

test('without admins every login is refused', () => {
	for (const value of [undefined, '', ' , '])
		expect(checkAccess(request('GET', login), { ...allowed, admins: parseNames(value) })).toHaveProperty('refused');
});

test('each write needs the X-Sjel header', () => {
	for (const method of ['POST', 'PUT', 'PATCH', 'DELETE']) {
		expect(checkAccess(request(method, login), allowed)).toHaveProperty('refused');
		expect(checkAccess(request(method, { ...login, 'X-Sjel': '0' }), allowed)).toHaveProperty(
			'refused'
		);
		expect(checkAccess(request(method, { ...login, 'X-Sjel': '1' }), allowed)).toHaveProperty(
			'login'
		);
	}
});

test('the development login must be an admin too', () => {
	expect(checkAccess(request('GET', {}), allowed, 'me@example.com')).toHaveProperty('login');
	expect(checkAccess(request('GET', {}), allowed, 'other@example.com')).toHaveProperty('refused');
});

test('only a listed device gets in, also with the right login', () => {
	const from = (device: string) =>
		checkAccess(request('GET', { ...login, 'X-Forwarded-For': device }), allowed);
	expect(from('fd7a::1')).toHaveProperty('login');
	for (const other of ['', '100.64.0.2', '100.64.0.1, 100.64.0.2', '100.64.0.2, 100.64.0.1'])
		expect(from(other)).toEqual({ refused: 'This device has no access.' });
	expect(checkAccess(request('GET', login), { ...allowed, devices: parseNames('') })).toHaveProperty(
		'refused'
	);
});

test('the development login needs no device', () => {
	const none = new Request('http://sjel/');
	expect(checkAccess(none, allowed, 'me@example.com')).toHaveProperty('login');
});

import { expect, test } from 'bun:test';
import { sourceLink } from './ticket.js';

const link = (notes: string, url = '') => sourceLink({ url, notes });

test('a ticket opens its PDF in the vault, and a page goes first', () => {
	expect(link('Atlas/Events/Trips/Tickets/2031-05-01 ZZ101 & more.pdf')).toBe('sjel://ticket?file=Atlas%2FEvents%2FTrips%2FTickets%2F2031-05-01%20ZZ101%20%26%20more.pdf');
	expect(link('Atlas/Events/Trips/Tickets/a.pdf', 'https://mail.example/1')).toBe('https://mail.example/1');
});

test('nothing else in the vault opens', () => {
	for (const notes of ['', 'Seen on the station', 'Areas/Papers/a.pdf', 'Atlas/Events/Trips/Tickets/a.md', 'Atlas/Events/Trips/../../../Areas/a.pdf', 'Atlas/Events/Trips/.hidden/a.pdf', 'Atlas/Events/Trips//a.pdf', '/Atlas/Events/Trips/a.pdf', 'Atlas/Events/Trips/.pdf'])
		expect(link(notes)).toBe('');
});

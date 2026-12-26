/**
 * Serves the production build on 127.0.0.1 the way Tailscale Serve does: it removes the login header
 * of the client, sets its own and forwards to the Unix socket. For screenshots and measurements on this Mac.
 *
 *   bun run build && bun test/serve.ts <data folder> [port]
 */
import { ZONE } from '../src/lib/overview-time.js';
import { addDays, localTime } from '../src/lib/trips/time.js';
import { mkdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { DEVICE_HEADER, LOGIN_HEADER } from '../src/lib/server/access.js';

const data = process.argv[2];
const port = Number(process.argv[3] ?? 5181);
if (!data || !port) throw new Error('Usage: bun test/serve.ts <data folder> [port]');
mkdirSync(data, { recursive: true });
const socket = `/tmp/sjel-web-${process.pid}.sock`;
const login = 'me@example.com';
const device = '100.64.0.1';
/** Days from Monday. */
const WEEK = [
	{ source: 'shared', title: 'Ferry to the lighthouse', day: 0, from: '18:00', until: '20:30' },
	{ source: 'main', title: 'Workshop on tides', day: 1, from: '08:00', until: '10:30' },
	{ source: 'shared', title: 'Harbour walk', day: 1, from: '09:00', until: '10:00' },
	{ source: 'main', title: 'Dentist', day: 2, from: '13:15', until: '13:45' },
	{ source: 'main', title: 'Plan the boat repair', day: 3, from: '08:30', until: '09:30' },
	{ source: 'shared', title: 'Dinner with the crew', day: 3, from: '17:30', until: '20:00' },
	{ source: 'main', title: 'Climbing', day: 5, from: '14:00', until: '16:30' }
];
const calendar = join(resolve(data), `calendar-${process.pid}.sock`);
if (process.env.SJEL_DEMO_CALENDAR) {
	Bun.serve({
		unix: calendar,
		fetch(request) {
			const { searchParams } = new URL(request.url);
			const dates = Array.from({ length: Number(searchParams.get('days')) }, (_, i) => addDays(searchParams.get('start')!, i));
			const today = localTime(Date.now(), ZONE).date;
			const weekday = (date: string) => (new Date(date).getUTCDay() + 6) % 7;
			// An event keeps its date in every view. Each title occurs once in seven days, so a check can look for it.
			const events = dates.flatMap((date) => [
				...(weekday(date) === weekday(today)
					? [
							{ source: 'shared', title: 'Market day', start: date, end: addDays(date, 1), url: null },
							{ source: 'main', title: 'Museum tour', start: `${date}T09:30:00Z`, end: `${date}T11:00:00Z`, url: 'https://calendar.google.com/calendar/event?eid=demo' }
						]
					: []),
				...WEEK.filter(({ day }) => day === weekday(date)).map(({ source, title, from, until }) => ({ source, title, start: `${date}T${from}:00Z`, end: `${date}T${until}:00Z`, url: null }))
			]);
			return Response.json({ schema: 1, calendars: [
				{ key: 'main', name: 'Personal', primary: true, available: true },
				{ key: 'shared', name: 'Salt Coast', primary: false, available: true }
			], events });
		}
	});
}
const app = Bun.spawn([process.execPath, join(import.meta.dir, '../build/index.js')], {
	env: {
		PATH: process.env.PATH,
		SOCKET_PATH: socket,
		SJEL_DATA_DIR: resolve(data),
		SJEL_ADMINS: login,
		SJEL_DEVICES: device,
		SJEL_QUEUE_DIR: process.env.SJEL_QUEUE_DIR,
		SJEL_STATUS_DIR: process.env.SJEL_STATUS_DIR,
		SJEL_CALENDAR_SOCKET: process.env.SJEL_DEMO_CALENDAR ? calendar : undefined,
		SJEL_QUEUE_CONTROL: process.env.SJEL_QUEUE_CONTROL,
		SJEL_RAIL_SOCKET: process.env.SJEL_RAIL_SOCKET,
		SJEL_GOOGLE_MAP_ID: process.env.SJEL_GOOGLE_MAP_ID
	},
	stdio: ['ignore', 'inherit', 'inherit']
});
const proxy = Bun.serve({
	hostname: '127.0.0.1',
	port,
	fetch(request) {
		const { pathname, search } = new URL(request.url);
		const headers = new Headers(request.headers);
		headers.set(LOGIN_HEADER, headers.get('cookie')?.includes('demo_denied=1') ? 'denied@example.com' : login);
		headers.set(DEVICE_HEADER, device);
		return fetch(`http://127.0.0.1:${port}${pathname}${search}`, {
			method: request.method,
			headers,
			body: request.body,
			redirect: 'manual',
			decompress: false,
			unix: socket
		});
	}
});
console.log(`${proxy.url} with app process ${app.pid} on ${socket}`);
for (const signal of ['SIGINT', 'SIGTERM'] as const) process.on(signal, () => app.kill(signal));
await app.exited;
process.exit();

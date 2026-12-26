import { calendar } from '#lib/server/overview/calendar.js';

export async function GET({ url }: { url: URL }) {
	const { status, days, calendars } = await calendar(url.searchParams.get('start') ?? '', Number(url.searchParams.get('days')));
	if (status === 400) return Response.json({ error: 'Use a start date and 1 or 7 days.' }, { status });
	return Response.json({ schema: 1, state: days ? 'ok' : status === 503 ? 'disconnected' : 'unavailable', days, calendars },
		{ headers: { 'cache-control': 'private, no-store' } });
}

import { getApp } from '#lib/server/app.js';
import { ZONE } from '#lib/overview-time.js';
import { listTrips, readTrip } from '#lib/server/trips/service.js';
import { shortlistKinds, valueText } from '#lib/trips/custom.js';
import { costsOf, travelOf } from '#lib/trips/insights.js';
import type { Plan } from '#lib/trips/model.js';
import { localTime } from '#lib/trips/time.js';
import { counted } from '#lib/ui/text.js';
import type { PageServerLoad } from './$types.js';

const MOST = 4;

/** The numbers of a whole trip. The texts of its items stay on the server. */
const outline = (plan: Plan) => ({
	start: plan.start,
	end: plan.end,
	windows: plan.windows,
	length: plan.length,
	days: plan.days.length,
	currency: plan.currency,
	costs: costsOf(plan).totals.map(({ currency, minor }) => ({ currency, minor })),
	unpriced: costsOf(plan).missing,
	travel: travelOf(plan),
	route: plan.shortlist.find((o) => o.kind === 'route' && o.status === 'favourite')?.title ?? '',
	shortlist: shortlistKinds(plan).flatMap(({ label, options }) => {
		const open = options.filter((o) => o.status !== 'out');
		const best = open.filter((o) => o.status === 'favourite').length;
		return open.length ? [`${label}: ${open.length}${best ? `, ${counted(best, 'favourite')}` : ''}`] : [];
	}),
	/** Own fields of the trip. The ones from a note stay out, because there are many and they describe the note. */
	own: plan.custom.fields
		.filter((f) => !f.id.startsWith('vault-') && Object.hasOwn(plan.custom.values, f.id))
		.map((f) => ({ name: f.name, value: valueText(f, plan.custom.values[f.id]) })),
	open: plan.questions.filter((q) => !q.answer.trim()).map((q) => q.text)
});

export const load: PageServerLoad = ({ url }) => {
	const { db } = getApp();
	// The trips that are still open come first, because someone compares those.
	const trips = listTrips(db)
		.filter((trip) => !trip.newer && trip.status !== 'cancelled')
		.sort((a, b) => Number(!!a.start) - Number(!!b.start) || b.windows.length - a.windows.length || a.title.localeCompare(b.title));
	const asked = new Set(url.searchParams.getAll('trip'));
	const today = localTime(Date.now(), ZONE).date;
	const first = trips.filter((t) => !t.start || t.start > today);
	const chosen = (asked.size ? trips.filter((t) => asked.has(t.id)) : first).slice(0, asked.size ? MOST : 3);
	return {
		trips: trips.map(({ id, title }) => ({ id, title })),
		most: MOST,
		chosen: chosen.map(({ id, title }) => ({ id, title, ...outline(readTrip(db, id).plan) }))
	};
};

import type { TripView } from './model.js';

/** The answer with the trip that the service worker stores. The goals have their own: `life/offline.ts`. */
export const COPY_PATH = '/api/trips/offline';
/** The page that shows it. */
export const OFFLINE_PAGE = '/trips/offline';

export type OfflineCopy = { schema: 1; saved_at: number; trip: TripView | null };

/** A client must understand both the envelope and the plan before it replaces a usable copy. */
export function decodeCopy(value: unknown): OfflineCopy | null {
	const copy = value as Partial<OfflineCopy> | null;
	if (copy?.schema !== 1 || typeof copy.saved_at !== 'number' || !Number.isSafeInteger(copy.saved_at) || copy.saved_at < 0) return null;
	const { trip } = copy;
	if (trip === null) return { schema: 1, saved_at: copy.saved_at, trip };
	if (!trip?.id || !Number.isSafeInteger(trip.revision) || trip.plan?.format !== 1) return null;
	const { plan } = trip;
	if (!plan.timezone || !plan.custom || !Array.isArray(plan.days) || !plan.days.length || !plan.days.every((day) => Array.isArray(day?.items))) return null;
	if (![plan.types, plan.sources, plan.windows, plan.shortlist, plan.questions, trip.loose, trip.packing].every(Array.isArray)) return null;
	if (!trip.places || !trip.gear) return null;
	return { schema: 1, saved_at: copy.saved_at, trip };
}

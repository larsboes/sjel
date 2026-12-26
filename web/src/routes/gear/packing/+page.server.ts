import { getApp } from '#lib/server/app.js';
import { isPackable } from '#lib/gear/lists.js';
import { readItems } from '#lib/server/gear/items.js';
import { canEdit } from '#lib/server/records/edit.js';
import { currentTrip } from '#lib/server/trips/service.js';

/** Every packable item. The page chooses by the kind of trip, so this never reads the address. */
export function load() {
	const { db } = getApp();
	const current = currentTrip(db, Date.now());
	const trip = current?.today?.packing ? { id: current.trip.id, title: current.trip.title, ...current.today.packing } : null;
	return { items: readItems(db).filter(isPackable), editable: canEdit(db, 'items'), trip };
}

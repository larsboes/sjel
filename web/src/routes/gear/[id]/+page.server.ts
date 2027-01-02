import { scanNames, thingsToTry } from '#lib/server/rooms/store.js';
import { error } from '@sveltejs/kit';
import { getApp } from '#lib/server/app.js';
import { recordContext } from '#lib/server/explore/neighbors.js';
import { readItems, readRecord } from '#lib/server/gear/items.js';
import { itemPage } from '#lib/gear/lists.js';
import { pictures } from '#lib/server/gear/pictures.js';
import { canEdit } from '#lib/server/records/edit.js';
import { FIELDS } from '#lib/server/records/fields.js';
import { formOf } from '#lib/server/records/pages.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) => {
	const { db, dataDir, snapshots } = getApp();
	const record = readRecord(db, params.id);
	if (!record) error(404, 'This item does not exist.');
	const items = readItems(db);
	const { status, packable, pack_location } = FIELDS.items;
	return {
		scans: thingsToTry(db, params.id).length ? scanNames(db) : [],
		...itemPage(items, record, pictures(dataDir, items)),
		picture: pictures(dataDir, items, 'large')(params.id),
		options: { status: status!.choices!, packable: packable!.choices!, pack_location: pack_location!.choices! },
		/** What the form for the packing and the place does not have. It has the price of a wish. */
		more: formOf('items', record.fields, ['summary', 'model', 'material', 'quantity', 'barcode', 'purchased_at', ...(record.item.status === 'wishlist' ? [] : ['price_eur'])]),
		editable: canEdit(db, 'items'),
		ontology: recordContext(db, snapshots, `gear:${params.id}`, { recordKind: 'items', recordId: params.id })
	};
};

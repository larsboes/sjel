import { getApp } from '#lib/server/app.js';
import { readItems } from '#lib/server/gear/items.js';
import { pictures } from '#lib/server/gear/pictures.js';
import { canEdit } from '#lib/server/records/edit.js';
import { formOf } from '#lib/server/records/pages.js';

/** Every item. The page filters them, so this never reads the address. */
export function load() {
	const { db, dataDir } = getApp();
	const items = readItems(db);
	const picture = pictures(dataDir, items);
	return {
		items,
		pictures: Object.fromEntries(items.map(({ id }) => [id, picture(id)]).filter(([, address]) => address)) as Record<string, string>,
		form: formOf('items', { status: 'owned' }, ['status', 'category', 'summary', 'brand', 'model', 'size', 'color', 'location', 'container']),
		editable: canEdit(db, 'items')
	};
}

import { asText, webAddress } from '#lib/server/gear/items.js';
import { loadRecord } from '#lib/server/records/load.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ params }) =>
	loadRecord('events', params.id, ({ fields }) => {
		const page = webAddress(asText(fields.url));
		const point = Array.isArray(fields.coordinates) ? fields.coordinates.map(asText).join(',') : '';
		return [
			...(page ? [{ href: page, label: 'Open the page' }] : []),
			...(point ? [{ href: `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(point)}`, label: 'Open in Google Maps' }] : [])
		];
	});

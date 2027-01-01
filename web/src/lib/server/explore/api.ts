import { getApp } from '../app.js';
import { answer, jsonWithETag, parseJson, readJsonBytes } from '../body.js';
import { projections } from '../cache.js';
import { notifyChange } from '../events.js';
import { changeLink, readChange } from './changes.js';
import { life, technology } from './data.js';

export function routes(people: boolean) {
	return {
		/** `?technology=all` gives the inventory with every package, for the page that joins it with these records. */
		GET: ({ url, request }: { url: URL; request: Request }) => {
			const { db, snapshots } = getApp();
			const isTech = !people && url.searchParams.get('technology') === 'all';
			const data = isTech
				? projections.get('api/explore:tech', db, snapshots, ['stack', 'stars', 'decisions', 'templates'], '', () =>
						technology(snapshots, { every: true, db })
					)
				: projections.get(`api/explore:life:${people}`, db, snapshots, ['notes', 'films'], '', () =>
						life(db, snapshots, people)
					);
			return jsonWithETag(request, data, { ...data, saved_at: 0 });
		},
		POST: ({ request, locals }: { request: Request; locals: App.Locals }) =>
			answer(async () => {
				const change = readChange(parseJson(await readJsonBytes(request, 8192)));
				const { db, snapshots } = getApp();
				const result = db.transaction(() => {
					const data = change.relation === 'about' ? technology(snapshots, { every: true, db }) : life(db, snapshots, people);
					return changeLink(db, data, locals.login, change);
				}).immediate();
				notifyChange('explore', change.relation);
				return result;
			})
	};
}

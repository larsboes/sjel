import { getApp } from '../app.js';
import { answer, parseJson, readJsonBytes } from '../body.js';
import { changeLink, readChange } from './changes.js';
import { life, technology } from './data.js';

export function routes(people: boolean) {
	return {
		/** `?technology=all` gives the inventory with every package, for the page that joins it with these records. */
		GET: ({ url }: { url: URL }) => {
			const { db, snapshots } = getApp();
			if (!people && url.searchParams.get('technology') === 'all') return Response.json(technology(snapshots, { every: true, db }));
			return Response.json(life(db, snapshots, people));
		},
		POST: ({ request, locals }: { request: Request; locals: App.Locals }) =>
			answer(async () => {
				const change = readChange(parseJson(await readJsonBytes(request, 8192)));
				const { db, snapshots } = getApp();
				return db.transaction(() => {
					const data = change.relation === 'about' ? technology(snapshots, { every: true, db }) : life(db, snapshots, people);
					return changeLink(db, data, locals.login, change);
				}).immediate();
			})
	};
}

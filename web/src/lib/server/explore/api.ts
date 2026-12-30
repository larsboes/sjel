import { getApp } from '../app.js';
import { answer, parseJson, readJsonBytes } from '../body.js';
import { changeLink, readChange } from './changes.js';
import { life } from './data.js';

export function routes(people: boolean) {
	return {
		GET: () => {
			const { db, snapshots } = getApp();
			return Response.json(life(db, snapshots, people));
		},
		POST: ({ request, locals }: { request: Request; locals: App.Locals }) =>
			answer(async () => {
				const change = readChange(parseJson(await readJsonBytes(request, 8192)));
				const { db, snapshots } = getApp();
				return db.transaction(() => changeLink(db, life(db, snapshots, people), locals.login, change)).immediate();
			})
	};
}

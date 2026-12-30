import { getApp } from '../app.js';
import { answer, parseJson, readJsonBytes } from '../body.js';
import { life } from '../explore/data.js';
import { act } from './actions.js';
import { MAX_EDIT_BYTES } from './requests.js';

type Event = { params: { name: string }; request: Request; locals: App.Locals };
/** One address for people and one for everything else, like Explore. */
export const actionRoute = (people: boolean) => ({
	POST: ({ params, request, locals }: Event) =>
		answer(async () => {
			const input = parseJson(await readJsonBytes(request, MAX_EDIT_BYTES));
			const { db, snapshots } = getApp();
			return act({ db, login: locals.login, people, graph: () => life(db, snapshots, people) }, params.name, input);
		})
});

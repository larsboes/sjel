import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { planning } from '#lib/server/finance/planning.js';
import { saveScenario, scenarios, setArchived } from '#lib/server/finance/scenarios.js';
import { freshness } from '#lib/server/overview/views.js';
import type { RequestHandler } from './$types.js';

const read = async (request: Request) => parseJson(await readJsonBytes(request, 64 * 1024));

export const GET: RequestHandler = () => Response.json({
	schema: 1, currency: 'EUR', units: { 'balances[]': 'EUR cents', otherMonetaryFields: 'EUR' },
	monthIndex: 'year * 12 + month - 1', scenarios: scenarios(getApp().db)
}, { headers: { 'Content-Disposition': 'attachment; filename="funding-scenarios.json"' } });

export const POST: RequestHandler = ({ request, locals }) => answer(async () => {
	const { db, snapshots } = getApp();
	const id = saveScenario(db, locals.login, await read(request), () => {
		const now = Date.now();
		const data = snapshots.get('finance');
		return planning(db, data.state === 'ok' ? data.data : null, freshness('finance', data, now), now);
	});
	return { id, scenarios: scenarios(db) };
});

export const PATCH: RequestHandler = ({ request, locals }) => answer(async () => {
	const { db } = getApp();
	setArchived(db, locals.login, await read(request));
	return { scenarios: scenarios(db) };
});

import { parseJson, readJsonBytes, RequestError } from '#lib/server/body.js';
import { findStations, MAX_SEARCH_BYTES } from '#lib/server/journeys/rail.js';
import type { RequestHandler } from './$types.js';

export const POST: RequestHandler = async ({ request }) => {
	try {
		const { status, body } = await findStations(parseJson(await readJsonBytes(request, MAX_SEARCH_BYTES)));
		return Response.json(body, { status });
	} catch (error) {
		if (error instanceof RequestError) return Response.json({ error: 'invalid' }, { status: error.status });
		throw error;
	}
};

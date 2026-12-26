import { parseJson, readJsonBytes, RequestError } from '#lib/server/body.js';
import { MAX_SEARCH_BYTES, search } from '#lib/server/journeys/rail.js';
import type { RequestHandler } from './$types.js';

/** A POST keeps the stations and times out of the address, so out of every log. */
export const POST: RequestHandler = async ({ request }) => {
	try {
		const { status, body } = await search(parseJson(await readJsonBytes(request, MAX_SEARCH_BYTES)));
		return Response.json(body, { status });
	} catch (error) {
		if (error instanceof RequestError) return Response.json({ error: 'invalid' }, { status: error.status });
		throw error;
	}
};

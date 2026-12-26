import { parseJson, readJsonBytes, RequestError } from '#lib/server/body.js';
import { control, MAX_ACTION_BYTES, readCommand } from '#lib/server/queue/control.js';
import type { RequestHandler } from './$types.js';

/** The job ID is in the body, so no address and no log has it. */
export const POST: RequestHandler = async ({ request }) => {
	try {
		const { status, body } = await control(readCommand(parseJson(await readJsonBytes(request, MAX_ACTION_BYTES))));
		return Response.json(body, { status });
	} catch (error) {
		if (error instanceof RequestError) return Response.json({ error: 'failed' }, { status: error.status });
		throw error;
	}
};

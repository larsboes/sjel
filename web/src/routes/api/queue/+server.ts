import { readQueue } from '#lib/server/queue/live.js';

export async function GET() {
	return Response.json(await readQueue());
}

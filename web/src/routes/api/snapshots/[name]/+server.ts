import { getApp } from '#lib/server/app.js';
import { answer, readJsonBytes, RequestError } from '#lib/server/body.js';
import { MAX_SNAPSHOT_BYTES } from '#lib/server/limits.js';
import { isSnapshotName } from '#lib/server/overview/schemas.js';
import type { RequestHandler } from './$types.js';

export const PUT: RequestHandler = ({ params, request }) =>
	answer(async () => {
		const { name } = params;
		if (!isSnapshotName(name)) throw new RequestError(404, `There is no snapshot "${name}".`);
		const bytes = await readJsonBytes(request, MAX_SNAPSHOT_BYTES);
		getApp().snapshots.put(name, bytes);
		return { saved: name, bytes: bytes.byteLength };
	});

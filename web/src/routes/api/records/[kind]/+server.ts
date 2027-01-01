import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { canEdit, changeRecords, createRecord } from '#lib/server/records/edit.js';
import { similarTasks } from '#lib/server/overview/similar.js';
import { isKind } from '#lib/server/records/fields.js';
import { MAX_EDIT_BYTES, parseEdits, parseKind, parseNew } from '#lib/server/records/requests.js';
import { FORMAT, readAllShared, stateOf } from '#lib/server/records/store.js';
import type { RequestHandler } from './$types.js';

/** Every record of a kind. A device sends the ETag of its copy and gets 304 while nothing changed. */
export const GET: RequestHandler = ({ params: { kind }, request }) => {
	if (!isKind(kind)) return Response.json({ error: 'There is no such kind of record.' }, { status: 404 });
	const { db } = getApp();
	const headers = { ETag: stateOf(db, kind) };
	if (request.headers.get('If-None-Match') === headers.ETag) return new Response(null, { status: 304, headers });
	const records = readAllShared(db, kind);
	return Response.json({ schema: FORMAT, kind, editable: canEdit(db, kind), records, ...(kind === 'tasks' ? { similar: similarTasks(records) } : {}) }, { headers });
};

export const POST: RequestHandler = ({ params, request, locals }) =>
	answer(async () => {
		const kind = parseKind(params.kind);
		return createRecord(getApp().db, kind, locals.login, parseNew(parseJson(await readJsonBytes(request, MAX_EDIT_BYTES))));
	});

/** Changes several records, all or none. */
export const PATCH: RequestHandler = ({ params, request, locals }) =>
	answer(async () => {
		const kind = parseKind(params.kind);
		return changeRecords(getApp().db, kind, locals.login, parseEdits(parseJson(await readJsonBytes(request, MAX_EDIT_BYTES))));
	});

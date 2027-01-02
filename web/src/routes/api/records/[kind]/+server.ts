import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes } from '#lib/server/body.js';
import { canEdit, changeRecords, createRecord } from '#lib/server/records/edit.js';
import { similarTasks } from '#lib/server/overview/similar.js';
import { isKind } from '#lib/server/records/fields.js';
import { MAX_EDIT_BYTES, parseEdits, parseKind, parseNew } from '#lib/server/records/requests.js';
import { changeCursor, changesSince, FORMAT, readAllShared, stateOf } from '#lib/server/records/store.js';
import type { RequestHandler } from './$types.js';

/** Every record of a kind, or only the changes with `?since=<cursor>`. A device sends the state of its copy as `If-None-Match`. */
export const GET: RequestHandler = ({ params: { kind }, url, request }) => {
	if (!isKind(kind)) return Response.json({ error: 'There is no such kind of record.' }, { status: 404 });
	const { db } = getApp();
	const sinceRaw = url.searchParams.get('since');
	if (sinceRaw !== null && /^\d+$/.test(sinceRaw)) {
		const delta = changesSince(db, kind, Number(sinceRaw), request.headers.get('If-None-Match'));
		if (!delta) return Response.json({ error: 'This copy is too old for a list of changes. Load the full list.' }, { status: 410 });
		const headers = { ETag: stateOf(db, kind) };
		const hasChanges = delta.changed.length > 0 || delta.deleted.length > 0;
		if (!hasChanges) return new Response(null, { status: 304, headers });
		const similar = kind === 'tasks' ? similarTasks(readAllShared(db, 'tasks')) : undefined;
		return Response.json(
			{ schema: FORMAT, kind, delta: true, cursor: delta.cursor, editable: canEdit(db, kind), changed: delta.changed, deleted: delta.deleted, ...(similar ? { similar } : {}) },
			{ headers }
		);
	}
	const headers = { ETag: stateOf(db, kind) };
	if (request.headers.get('If-None-Match') === headers.ETag) return new Response(null, { status: 304, headers });
	const records = readAllShared(db, kind);
	const editable = canEdit(db, kind);
	const cursor = editable ? changeCursor(db) : undefined;
	return Response.json(
		{ schema: FORMAT, kind, ...(cursor !== undefined ? { cursor } : {}), editable, records, ...(kind === 'tasks' ? { similar: similarTasks(records) } : {}) },
		{ headers }
	);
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

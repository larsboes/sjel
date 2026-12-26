import { getApp } from '#lib/server/app.js';
import { answer, parseJson, readJsonBytes, RequestError } from '#lib/server/body.js';
import { changeRecords, deleteRecord } from '#lib/server/records/edit.js';
import { MAX_EDIT_BYTES, parseDelete, parseEdit, parseKind } from '#lib/server/records/requests.js';
import { readShared } from '#lib/server/records/store.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ params }) =>
	answer(async () => {
		const record = readShared(getApp().db, parseKind(params.kind), params.id);
		if (!record) throw new RequestError(404, 'This record does not exist.');
		return record;
	});

export const PATCH: RequestHandler = ({ params, request, locals }) =>
	answer(async () => {
		const kind = parseKind(params.kind);
		const edit = parseEdit(parseJson(await readJsonBytes(request, MAX_EDIT_BYTES)));
		return changeRecords(getApp().db, kind, locals.login, [{ id: params.id, ...edit }]);
	});

export const DELETE: RequestHandler = ({ params, request, locals }) =>
	answer(async () => {
		const kind = parseKind(params.kind);
		const { revision } = parseDelete(parseJson(await readJsonBytes(request, MAX_EDIT_BYTES)));
		return deleteRecord(getApp().db, kind, locals.login, params.id, revision);
	});

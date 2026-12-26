import { RequestError } from '../body.js';
import { anything, filled, list, object, optional, record, ShapeError, text, type Shape } from '../shape.js';
import type { Edit } from './edit.js';
import { isKind, type RecordKind } from './fields.js';

export const MAX_EDIT_BYTES = 1024 * 1024;

export const checked =
	<T>(shape: Shape<T>) =>
	(value: unknown): T => {
		try {
			return shape(value, '');
		} catch (error) {
			if (error instanceof ShapeError) throw new RequestError(422, error.message);
			throw error;
		}
	};

export function parseKind(value: string): RecordKind {
	if (!isKind(value)) throw new RequestError(404, 'There is no such kind of record.');
	return value;
}

export const parseNew = checked(
	object({ id: filled, name: filled, values: optional(record(anything), {}), text: optional(text, '') })
);
const edit = {
	revision: filled,
	values: optional(record(anything), {}),
	name: optional<string | undefined>(filled, undefined),
	text: optional<string | undefined>(text, undefined)
};
export const parseEdit = checked(object(edit));
const edits = checked(object({ edits: list(object({ id: filled, ...edit })) }));
export const parseEdits = (value: unknown): Edit[] => edits(value).edits;
export const parseDelete = checked(object({ revision: filled }));

const undo = checked(object({ batch: filled }));
export const parseUndo = (value: unknown) => undo(value).batch;

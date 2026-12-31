import { exactly, filled, list, object, optional, ShapeError, text, type Of, type Shape } from '../shape.js';

const fields = {
	name: filled,
	/** What it is for, in one line. */
	summary: optional(text, ''),
	/** The project that holds the template. Its tools are the tools of the template. */
	source: optional(text, ''),
	/** Technologies by name and packages by ID, such as `npm:vite`, beside the ones of `source`. */
	uses: optional(list(filled), []),
	/** The projects made from it, as `<folder>/<name>` below ~/Developer. */
	projects: optional(list(filled), [])
};
const shape = object(fields);

/** Somebody writes this list by hand, so a wrong field is refused instead of ignored. */
const template: Shape<Of<typeof shape>> = (value, path) => {
	const row = shape(value, path);
	const unknown = Object.keys(value as object).find((key) => !Object.hasOwn(fields, key));
	if (unknown) throw new ShapeError(`${path} has the unknown field "${unknown}". The fields are ${Object.keys(fields).join(', ')}.`);
	return row;
};
const unique: Shape<Of<typeof shape>[]> = (value, path) => {
	const rows = list(template)(value, path);
	const twice = rows.find((row, i) => rows.findIndex((other) => other.name === row.name) !== i);
	if (twice) throw new ShapeError(`${path} names the template "${twice.name}" twice.`);
	return rows;
};

/** The starting points that projects are made from, from ~/.config/sjel/templates.toml. */
export const templates = object({ schema_version: exactly(1), generated: text, templates: unique });

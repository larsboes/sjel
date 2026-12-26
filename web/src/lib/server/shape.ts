/**
 * Checks the shape of JSON from another tool. A check returns the typed value or throws with the path of the
 * first wrong field. Unknown fields pass, so a writer can add one before the app knows it.
 */
export class ShapeError extends Error {}

export type Shape<T> = (value: unknown, path: string) => T;
export type Of<S> = S extends Shape<infer T> ? T : never;

function fail(path: string, wanted: string): never {
	throw new ShapeError(`${path || 'The document'} is not ${wanted}.`);
}

export const text: Shape<string> = (value, path) =>
	typeof value === 'string' ? value : fail(path, 'a text');
export const filled: Shape<string> = (value, path) =>
	text(value, path).trim() ? (value as string) : fail(path, 'a filled text');
export const number: Shape<number> = (value, path) =>
	typeof value === 'number' && Number.isFinite(value) ? value : fail(path, 'a number');
export const integer: Shape<number> = (value, path) =>
	Number.isSafeInteger(value) ? (value as number) : fail(path, 'a whole number');
export const flag: Shape<boolean> = (value, path) =>
	typeof value === 'boolean' ? value : fail(path, 'true or false');
export const anything: Shape<unknown> = (value) => value;

export const exactly =
	<const T extends string | number>(wanted: T): Shape<T> =>
	(value, path) =>
		value === wanted ? wanted : fail(path, JSON.stringify(wanted));

export const list =
	<T>(item: Shape<T>): Shape<T[]> =>
	(value, path) =>
		Array.isArray(value) ? value.map((v, i) => item(v, `${path}[${i}]`)) : fail(path, 'a list');

function plainObject(value: unknown, path: string): Record<string, unknown> {
	if (typeof value !== 'object' || value === null || Array.isArray(value))
		return fail(path, 'an object');
	return value as Record<string, unknown>;
}

export const record =
	<T>(item: Shape<T>): Shape<Record<string, T>> =>
	(value, path) =>
		Object.fromEntries(
			Object.entries(plainObject(value, path)).map(([k, v]) => [k, item(v, `${path}.${k}`)])
		);

export const object =
	<S extends Record<string, Shape<unknown>>>(fields: S): Shape<{ [K in keyof S]: Of<S[K]> }> =>
	(value, path) => {
		const source = plainObject(value, path);
		return Object.fromEntries(
			Object.entries(fields).map(([k, check]) => [k, check(source[k], path ? `${path}.${k}` : k)])
		) as { [K in keyof S]: Of<S[K]> };
	};

export const nullable =
	<T>(shape: Shape<T>): Shape<T | null> =>
	(value, path) =>
		value === null ? null : shape(value, path);

/** A field that some files do not have. */
export const optional =
	<T>(shape: Shape<T>, fallback: T): Shape<T> =>
	(value, path) =>
		value === undefined ? fallback : shape(value, path);

import { exactly, flag, integer, list, nullable, object, ShapeError, text, type Of, type Shape } from '../shape.js';

const oneOf =
	<const T extends string>(...wanted: T[]): Shape<T> =>
	(value, path) => {
		if (!wanted.includes(value as T)) throw new ShapeError(`${path} is not one of ${wanted.join(', ')}.`);
		return value as T;
	};
/** Only a web address becomes a link. */
const address: Shape<string | null> = (value, path) => {
	const found = nullable(text)(value, path);
	return found && /^https:\/\//i.test(found) ? found : null;
};

const repository = object({
	/** The path below ~/Developer, as in `stack`. */
	path: text,
	branch: nullable(text),
	/** The last one on the default branch of the remote. Without a remote, the one of the checkout. */
	commit: nullable(object({ id: text, subject: text, at: integer })),
	changed: integer,
	/** Commits that are on no branch of the remote. */
	ahead: integer,
	agents: list(object({ agent: text, title: text, turn: oneOf('agent', 'yours'), live: flag, at: integer })),
	/** `at` is when GitHub gave the answer. An old answer can be for another commit than `commit`. */
	checks: nullable(object({ state: oneOf('passed', 'failed', 'running', 'missing'), commit: text, at: integer, url: address })),
	release: nullable(object({ name: text, at: integer, url: address }))
});

/** `activity` from `web/push-activity`. Times are Unix milliseconds, except `generated`. */
export const activity = object({
	schema_version: exactly(1),
	generated: text,
	/** The sources that did not answer. */
	problems: list(text),
	repos: list(repository),
	jobs: list(object({ name: text, state: oneOf('ok', 'failed', 'running', 'missing'), exit: nullable(integer) })),
	nodes: list(
		object({
			name: text,
			/** An `on_demand` node without an answer is off. Any other one is unknown. */
			state: oneOf('on', 'off', 'unknown'),
			on_demand: flag,
			generated: nullable(integer),
			alerts: integer,
			failed: integer,
			services: list(object({ name: text, state: text }))
		})
	)
});
export type Activity = Of<typeof activity>;
export type Repository = Activity['repos'][number];

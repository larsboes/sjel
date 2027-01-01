/** The technologies, packages and repositories for the native apps, each with its details. So every tool also opens without a connection. */
import { finding, sources, worstFirst } from '#lib/server/overview/copies.js';
import { packages, repositories, technologyEntry, type loadAll } from '#lib/server/overview/views.js';

export const SCHEMA = 1;

export function toolsCopy(all: ReturnType<typeof loadAll>, now: number) {
	const { stack, stars } = all;
	const raw = new Map(stars?.repositories.map((one) => [one.name, one]));
	const known = stack ? new Set(stack.technologies.map((one) => one.name)) : new Set<string>();
	return {
		schema: SCHEMA,
		saved_at: now,
		sources: sources(all, ['stack', 'stars']),
		/** Null means that nobody knows them. */
		technologies: stack && stack.technologies.map((one) => {
			const { insteadOf, connectsTo, findings: _, ...rest } = technologyEntry(one, known);
			return { ...rest, instead_of: insteadOf, connects_to: connectsTo, findings: one.findings.map(finding).sort(worstFirst) };
		}),
		packages: stars && packages(stars, '', { state: '', kind: '', project: '' }, Infinity).rows,
		repositories: stars && repositories(stars, '', '', Infinity).rows.map(({ usedBy, ...rest }) => {
			const { topics, starred_at, own, fork, contributed } = raw.get(rest.name)!;
			return { ...rest, topics, used_by: usedBy, starred: Boolean(starred_at), own, forked: Boolean(fork), contributed: contributed !== null };
		})
	};
}

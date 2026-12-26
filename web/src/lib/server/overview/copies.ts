/** Shared parts of the answers that the native apps keep on the device. Their names are in snake case, and times are Unix milliseconds. */
import type { SnapshotName, Stack } from './schemas.js';
import { fixedVersions, isWebAddress, severityRank, type loadAll } from './views.js';

/** The state of each snapshot behind an answer. `at` is when it was measured, or null when nobody knows. */
export const sources = (all: ReturnType<typeof loadAll>, names: readonly SnapshotName[]) =>
	names.map((name) => {
		const { label, state, at } = all.freshness(name);
		return { name, label, state, at };
	});

type Raw = Stack['technologies'][number]['findings'][number];
/** Where someone can act on it: the project, or a target of the scan such as `brew/delta`. */
export const placeOf = (f: Raw) => f.project || f.target;
export const finding = (f: Raw) => ({
	place: placeOf(f), package: f.package, version: f.version, severity: f.severity, vuln: f.vuln,
	fixed_in: fixedVersions(f.fixed_in), url: isWebAddress(f.url) ? f.url : '', urgent: f.urgent
});
export type Finding = ReturnType<typeof finding>;

export const worstFirst = (a: Finding, b: Finding) =>
	Number(b.urgent) - Number(a.urgent) || severityRank(a.severity) - severityRank(b.severity) || a.package.localeCompare(b.package, 'en');

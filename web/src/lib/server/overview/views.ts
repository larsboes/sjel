import type { Decisions, Snapshot, SnapshotName, Stack, Stars } from './schemas.js';
import type { MachineSnapshot } from './mac.js';
import type { OpenTask } from './tasks.js';
import type { Loaded, SnapshotStore } from './snapshots.js';
import { formatAge, formatTime, parseTime } from '#lib/overview-time.js';
import { versionGroups } from '#lib/package-versions.js';
import { LIVE_FOR } from '#lib/projects/live.js';
import { projectList, type Project } from '#lib/projects.js';
import { technologyList, type Technology } from '#lib/technologies.js';
import { count, matcher, options } from '#lib/ui/filter.js';

export { matcher } from '#lib/ui/filter.js';

// --- Age of the data -------------------------------------------------------------------------------

const HOUR = 3600_000;
/** The atlas and the templates are written by hand, so their age says nothing. Each backup has its own times. */
export type Measured = Exclude<SnapshotName, 'atlas' | 'backups' | 'films' | 'templates'>;
/** The scan runs each night, and one can fall out while the laptop sleeps (`maximumScopeAge` on the Mac). */
const MAX_AGE: Record<Measured, number> = {
	tasks: 24 * HOUR,
	notes: 24 * HOUR,
	journal: 24 * HOUR,
	nightly: 36 * HOUR,
	decisions: 48 * HOUR,
	stack: 7 * 24 * HOUR,
	stars: 7 * 24 * HOUR,
	finance: 24 * HOUR,
	machine: 3 * HOUR,
	storage: 48 * HOUR,
	activity: LIVE_FOR,
	studio: 24 * HOUR
};
const LABELS: Record<Measured, string> = {
	tasks: 'Project tasks',
	notes: 'Project notes',
	journal: 'Journal',
	nightly: 'Nightly checks',
	decisions: 'Security scan',
	stack: 'Technologies and projects',
	stars: 'Repositories and packages',
	finance: 'Finance ledger',
	machine: 'Mac services & packages',
	storage: 'Mac storage',
	activity: 'Live activity',
	studio: 'Studio plan'
};
export const isMeasured = (name: string): name is Measured => Object.hasOwn(MAX_AGE, name);
/** The scopes that a full scan covers. A scan of one repository does not renew their times. */
const SCOPES = ['repos', 'apps', 'installed', 'posture'];

export type Freshness = {
	name: Measured;
	label: string;
	state: 'ok' | 'old' | 'missing' | 'unreadable';
	/** `5 hours ago`, or an empty text without data. */
	age: string;
	time: string;
	/** When the source was measured, in Unix milliseconds. Null when nobody knows. */
	at: number | null;
};

function measuredAt(data: Snapshot<Measured>): number | null {
	if (!('scope_times' in data)) return parseTime(data.generated);
	const times = SCOPES.map((scope) => data.scope_times[scope]);
	return times.includes(undefined) ? null : Math.min(...(times as number[])) * 1000;
}

export function freshness(
	name: Measured,
	loaded: Loaded<Snapshot<Measured>>,
	now: number
): Freshness {
	const base = { name, label: LABELS[name], age: '', time: '', at: null };
	if (loaded.state !== 'ok') return { ...base, state: loaded.state };
	const time = measuredAt(loaded.data);
	if (time === null) return { ...base, state: 'old', age: 'at an unknown time' };
	const age = now - time;
	// A time in the future means that a clock is wrong, so the age is not known either.
	const state = age > MAX_AGE[name] || age < -HOUR ? 'old' : 'ok';
	return { ...base, state, age: formatAge(time, now), time: formatTime(time), at: time };
}

/** `own` are the open tasks of the app. They join the ones from the vault, and show also without that snapshot. */
/** The journal is private and has its own page, as the Studio has, so no list of the other pages gets it. `activityOf` reads the activity. */
export type Shared = Exclude<Measured, 'journal' | 'activity' | 'studio'>;
const ALL_SHARED: Shared[] = ['decisions', 'stack', 'stars', 'tasks', 'notes', 'nightly', 'finance', 'machine', 'storage'];

export function loadAll(snapshots: SnapshotStore, own: OpenTask[] = [], only: readonly Shared[] = ALL_SHARED) {
	const wanted = new Set(only);
	const pick = <N extends Shared>(name: N): Loaded<Snapshot<N>> => (wanted.has(name) ? snapshots.get(name) : { state: 'missing' });
	const loaded = {
		decisions: pick('decisions'),
		stack: pick('stack'),
		stars: pick('stars'),
		tasks: pick('tasks'),
		notes: pick('notes'),
		nightly: pick('nightly'),
		finance: pick('finance'),
		machine: pick('machine'),
		storage: pick('storage')
	};
	return {
		decisions: loaded.decisions.state === 'ok' ? loaded.decisions.data : null,
		stack: loaded.stack.state === 'ok' ? loaded.stack.data : null,
		tasks: loaded.tasks.state === 'ok' ? { ...loaded.tasks.data, tasks: [...loaded.tasks.data.tasks, ...own] } : own.length ? { schema_version: 1 as const, generated: '', tasks: own } : null,
		notes: loaded.notes.state === 'ok' ? loaded.notes.data : null,
		nightly: loaded.nightly.state === 'ok' ? loaded.nightly.data : null,
		stars: loaded.stars.state === 'ok' ? loaded.stars.data : null,
		finance: loaded.finance.state === 'ok' ? loaded.finance.data : null,
		machine: loaded.machine.state === 'ok' ? loaded.machine.data : null,
		storage: loaded.storage.state === 'ok' ? loaded.storage.data : null,
		freshness: (name: Shared) => freshness(name, loaded[name], Date.now())
	};
}

// --- Security --------------------------------------------------------------------------------------

export type Fix = {
	package: string;
	current: string;
	latest: string;
	severity: string;
	reason: string;
	projects: string[];
};

/** Who acts on an update, as `route_update` in security/projects_overview.py sets it. */
const ROUTES: Record<string, string> = {
	you: 'Needs you',
	automatic: 'Updates itself',
	upstream: 'Waits for upstream',
	report: 'Reported only'
};
export const routeLabel = (route: string) => ROUTES[route] ?? 'Needs you';

const SEVERITIES = ['critical', 'high', 'medium', 'low'];
export function severityRank(severity: string): number {
	const rank = SEVERITIES.indexOf(severity);
	return rank < 0 ? SEVERITIES.length : rank;
}

/** The ranked queue: the decisions of the scan, then the updates that no rule can apply. */
export function security(decisions: Decisions) {
	const manual = new Map<string, Fix>();
	const waiting = new Map<string, Fix>();
	let automatic = 0;
	let reported = 0;
	for (const project of decisions.projects ?? []) {
		for (const update of project.updates) {
			if (update.route === 'automatic') automatic++;
			else if (update.route === 'report') reported++;
			else {
				// An update with an unknown route is shown as a manual one and never hidden.
				const group = update.route === 'upstream' ? waiting : manual;
				const key = `${update.package}@${update.latest}`;
				const fix = group.get(key) ?? {
					package: update.package,
					current: update.current,
					latest: update.latest,
					severity: update.severity,
					reason: update.reason,
					projects: []
				};
				if (severityRank(update.severity) < severityRank(fix.severity))
					fix.severity = update.severity;
				if (!fix.projects.includes(project.name)) fix.projects.push(project.name);
				group.set(key, fix);
			}
		}
	}
	const ranked = (fixes: Map<string, Fix>) =>
		[...fixes.values()].sort(
			(a, b) =>
				severityRank(a.severity) - severityRank(b.severity) || a.package.localeCompare(b.package)
		);
	const items = decisions.action_items.map((item) => ({
		id: item.id,
		target: item.target,
		title: item.title,
		why: item.why,
		command: item.action_command,
		urgent: item.hard_gate,
		answers: item.answers,
		evidence: item.evidence
	}));
	const fixes = ranked(manual);
	return {
		items,
		fixes,
		waiting: ranked(waiting),
		automatic,
		reported,
		count: items.length + fixes.length,
		urgent:
			decisions.status === 'urgent' ||
			items.some((i) => i.urgent) ||
			fixes.some((f) => f.severity === 'critical'),
		/** What the scan did not cover, or an empty text. */
		gap:
			decisions.scan_errors > 0
				? 'The scanner reported gaps, so this list can be incomplete.'
				: decisions.projects === null
					? 'The project updates were not measured with this scan.'
					: '',
		projects: (decisions.projects ?? []).map((project) => ({
			name: project.name,
			policy: project.policy,
			updates: project.updates.map((u) => ({
				package: u.package,
				current: u.current,
				latest: u.latest,
				severity: u.severity,
				vuln: u.vuln,
				route: routeLabel(u.route),
				reason: u.reason
			}))
		}))
	};
}

// --- Projects --------------------------------------------------------------------------------------

/** What the package list calls a global install (`THIS_MAC` in security/packages.py). */
export const THIS_MAC = 'This Mac';

type All = { decisions: Decisions | null; stack: Stack | null; stars: Stars | null };

/** Every project that a snapshot names. A project without a package or an update is in none of them. */
export function projectRows({ decisions, stack, stars }: All): Project[] {
	const found = new Map<string, Project>();
	const get = (name: string) => {
		const project = found.get(name) ?? {
			name,
			technologies: 0,
			packages: 0,
			findings: 0,
			updates: 0
		};
		found.set(name, project);
		return project;
	};
	for (const technology of stack?.technologies ?? []) {
		for (const use of technology.projects) {
			const project = get(use.name);
			project.technologies++;
			project.findings = use.findings;
		}
	}
	for (const pkg of stars?.packages ?? [])
		for (const by of new Set(pkg.uses.map((u) => u.by))) if (by !== THIS_MAC) get(by).packages++;
	for (const project of decisions?.projects ?? []) get(project.name).updates += project.updates.length;

	return [...found.values()];
}
export const repositoryPage = (name: string) => `/projects/${name.split('/').map(encodeURIComponent).join('/')}`;
/** The page of each place that a list names. A place that is no project, such as Homebrew, has none. */
export const placePages = (all: All): Record<string, string> => ({
	...Object.fromEntries(
		projectRows(all).map(({ name }) => [name, repositoryPage(name)])
	),
	[THIS_MAC]: `/map?at=${encodeURIComponent(`mac:${THIS_MAC}`)}`
});
export const projects = (all: All, search: string, filter: string) => projectList(projectRows(all), search, filter);

type Use = Stack['technologies'][number]['projects'][number]['uses'][number];
const versionOf = (use: Use) => use.versions.join(', ') || use.spec;

export function project(all: All, name: string) {
	const technologies = (all.stack?.technologies ?? []).flatMap((t) => {
		const use = t.projects.find((p) => p.name === name);
		if (!use) return [];
		const main = use.uses.find((u) => versionOf(u));
		return [
			{
				name: t.name,
				use: t.use,
				verdict: t.verdict,
				version: main ? versionOf(main) : '',
				findings: use.findings
			}
		];
	});
	const packages = (all.stars?.packages ?? []).flatMap((p) => {
		const versions = p.uses.filter((u) => u.by === name).map((u) => u.version);
		return versions.length
			? [{ id: p.id, name: p.name, kind: kindLabel(p.kind), version: versions.join(', ') }]
			: [];
	});
	const updates = all.decisions
		? (security(all.decisions).projects.find((p) => p.name === name) ?? null)
		: null;
	if (!technologies.length && !packages.length && !updates) return null;
	return {
		name,
		findings: technologies[0]?.findings ?? null,
		technologies: technologies.map(({ findings: _, ...rest }) => rest),
		packages,
		updates
	};
}

// --- Tools -----------------------------------------------------------------------------------------

export const technologyRows = (stack: Stack): Technology[] =>
	stack.technologies.map((t) => ({
		name: t.name,
		area: t.area,
		use: t.use,
		insteadOf: t.instead_of.map((i) => i.name),
		verdict: t.verdict,
		proposed: t.proposed,
		projects: t.projects.length,
		findings: t.findings.length,
		urgent: t.findings.some((f) => f.urgent)
	}));
export const technologies = (stack: Stack, search: string, verdict: string) => technologyList(technologyRows(stack), search, verdict);

export function technologyEntry(t: Stack['technologies'][number], known: ReadonlySet<string>) {
	const link = (r: { name: string; inferred: boolean }) => ({ ...r, known: known.has(r.name) });
	return {
		name: t.name,
		note: t.note,
		area: t.area,
		use: t.use,
		because: t.because,
		where: t.where,
		verdict: t.verdict,
		proposed: t.proposed,
		installed: t.installed,
		insteadOf: t.instead_of.map(link),
		connectsTo: t.connects_to.map(link),
		packages: t.packages,
		links: t.links.filter(isWebAddress),
		projects: t.projects.map((p) => ({
			name: p.name,
			// One line per package and version, without its folders.
			uses: [
				...new Set(
					p.uses.map((u) => `${u.id.slice(u.id.indexOf(':') + 1)} ${versionOf(u)}`.trim())
				)
			]
		})),
		findings: t.findings.map((f) => ({
			target: f.target,
			package: f.package,
			version: f.version,
			severity: f.severity,
			vuln: f.vuln,
			fixedIn: fixedVersions(f.fixed_in),
			url: isWebAddress(f.url) ? f.url : '',
			urgent: f.urgent
		}))
	};
}

export function technology(stack: Stack, name: string) {
	const t = stack.technologies.find((x) => x.name === name);
	if (!t) return null;
	return technologyEntry(t, new Set(stack.technologies.map((x) => x.name)));
}

/** The versions in a scanner text such as `vers:generic/>=3.11.18;vers:generic/>=3.12.16` or `1.0.1`. */
export function fixedVersions(text: string): string[] {
	return text
		.split(/[;,|]/)
		.map((part) => part.replace(/^\s*(?:vers:[^/]*\/)?>?=?\s*/, '').trim())
		.filter(Boolean);
}

/** Another scheme, such as `javascript:`, never becomes a link. */
export function isWebAddress(url: string): boolean {
	return /^https?:\/\//i.test(url);
}

type Repository = Stars['repositories'][number];
type Package = Stars['packages'][number];

const judged = (r: Repository) => Boolean(r.verdict || r.radar);
/** The filters of the Mac app (`StarFilter`). */
const REPOSITORY_FILTERS: Record<string, [string, (r: Repository) => boolean]> = {
	'': ['All', () => true],
	used: ['In use', (r) => r.uses.length > 0],
	undecided: ['In use, no verdict', (r) => r.uses.length > 0 && !judged(r)],
	unused: ['Starred, not in use', (r) => Boolean(r.starred_at) && !r.uses.length],
	own: ['Mine', (r) => r.own],
	forked: ['Forked', (r) => Boolean(r.fork)],
	contributed: ['Contributed', (r) => r.contributed !== null],
	judged: ['With a verdict', judged]
};

/** A match in the name comes before a match in the description. */
function byRelevance<T extends { name: string }>(
	rows: T[],
	search: string,
	then: (a: T, b: T) => number
): T[] {
	const inName = matcher(search);
	const rank = new Map(rows.map((row) => [row, search && !inName(row.name) ? 1 : 0]));
	return rows.sort((a, b) => rank.get(a)! - rank.get(b)! || then(a, b));
}

export function repositories(stars: Stars, search: string, filter: string, limit: number) {
	const matches = matcher(search);
	const found = stars.repositories.filter((r) =>
		matches(r.name, r.description, r.language, r.technology, ...r.topics)
	);
	const keep = (REPOSITORY_FILTERS[filter] ?? REPOSITORY_FILTERS['']!)[1];
	const shown = byRelevance(
		found.filter(keep),
		search,
		(a, b) => b.uses.length - a.uses.length || b.stars - a.stars
	);
	return {
		total: stars.repositories.length,
		count: shown.length,
		options: options(REPOSITORY_FILTERS, found),
		rows: shown.slice(0, limit).map((r) => ({
			name: r.name,
			description: r.description,
			language: r.language,
			stars: r.stars,
			archived: r.archived,
			private: r.private,
			verdict: r.verdict,
			radar: r.radar,
			technology: r.technology,
			usedBy: [...new Set(r.uses.map((u) => u.by))]
		}))
	};
}

const KIND_LABELS: Record<string, string> = {
	npm: 'npm',
	pypi: 'PyPI',
	cargo: 'Cargo',
	go: 'Go',
	brew: 'Homebrew',
	cask: 'Cask',
	app: 'App',
	obsidian: 'Obsidian',
	git: 'Git'
};
export const kindLabel = (kind: string) => KIND_LABELS[kind] ?? kind;

export const findingCount = (p: Package) =>
	Object.entries(p.findings).reduce((sum, [key, n]) => sum + (key === 'urgent' ? 0 : n), 0);

const PACKAGE_STATES: Record<string, [string, (p: Package) => boolean]> = {
	'': ['All', () => true],
	findings: ['With findings', (p) => findingCount(p) > 0],
	mixed: ['Multiple versions', (p) => new Set(p.uses.map((u) => u.version.trim()).filter(Boolean)).size > 1],
	undecided: ['No verdict', (p) => !p.verdict]
};

/** Newer Homebrew versions by package id. Null means that the Mac could not ask Homebrew. */
export function brewUpdates(machine: MachineSnapshot | null) {
	if (!machine?.outdated) return null;
	return new Map(machine.outdated.map((o) => [`${o.kind === 'cask' ? 'cask' : 'brew'}:${o.name}`, o]));
}

export function packages(
	stars: Stars,
	search: string,
	filters: { state: string; kind: string; project: string },
	limit: number,
	updates: ReturnType<typeof brewUpdates> = null
) {
	const states: typeof PACKAGE_STATES = updates
		? { ...PACKAGE_STATES, updates: ['Update ready', (p) => updates.has(p.id)] }
		: PACKAGE_STATES;
	const matches = matcher(search);
	const found = stars.packages.filter(
		(p) =>
			matches(p.name, p.id, p.description, p.repository, p.technology) &&
			(!filters.project || p.uses.some((u) => u.by === filters.project))
	);
	const ofKind = found.filter((p) => !filters.kind || p.kind === filters.kind);
	const keep = (states[filters.state] ?? states['']!)[1];
	const users = (p: Package) => new Set(p.uses.map((u) => u.by)).size;
	const shown = byRelevance(
		ofKind.filter(keep),
		search,
		(a, b) => users(b) - users(a) || a.name.localeCompare(b.name)
	);
	const names = new Set(stars.packages.flatMap((p) => p.uses.map((u) => u.by)));
	names.delete(THIS_MAC);
	return {
		total: stars.packages.length,
		count: shown.length,
		options: options(states, ofKind),
		kinds: [...new Set(stars.packages.map((p) => p.kind))]
			.map((kind) => ({
				value: kind,
				label: kindLabel(kind),
				count: count(found, (p) => p.kind === kind)
			}))
			.sort((a, b) => b.count - a.count || a.label.localeCompare(b.label)),
		projects: [THIS_MAC, ...[...names].sort((a, b) => a.localeCompare(b))],
		rows: shown.slice(0, limit).map((p) => ({
			id: p.id,
			name: p.name,
			kind: kindLabel(p.kind),
			description: p.description,
			repository: p.repository,
			technology: p.technology,
			verdict: p.verdict,
			findings: findingCount(p),
			urgent: p.findings.urgent ?? 0,
			...(updates?.has(p.id) && { latest: updates.get(p.id)!.latest }),
			uses: p.uses
		}))
	};
}

/** Why a package is here, what uses it, and what is left to do. It joins the snapshots and states no link that none of them has. */
export function packageDetail(all: All & { machine: MachineSnapshot | null }, id: string) {
	const p = all.stars?.packages.find((x) => x.id === id);
	if (!p) return null;
	const technology = p.technology ? all.stack?.technologies.find((t) => t.name === p.technology) : undefined;
	const groups = versionGroups(p.uses);
	const installs = new Set(groups.flatMap((g) => g.places.map((at) => `${at}\n${g.version}`)));
	// A finding names its package without the ecosystem. The place and the version together identify it.
	const findings = (technology ? technology.findings : [])
		.map((f) => ({ ...f, at: f.project || f.target }))
		.filter((f) => f.package === p.name && installs.has(`${f.at}\n${f.version}`))
		.map((f) => ({
			at: f.at,
			version: f.version,
			severity: f.severity,
			vuln: f.vuln,
			fixedIn: fixedVersions(f.fixed_in),
			url: isWebAddress(f.url) ? f.url : '',
			urgent: f.urgent
		}))
		.sort((a, b) => Number(b.urgent) - Number(a.urgent) || severityRank(a.severity) - severityRank(b.severity));
	const users = new Set(p.uses.map((u) => u.by));
	const twinCounts = new Map<string, number>();
	for (const candidate of all.stars!.packages) {
		if (candidate.name !== p.name) continue;
		for (const by of new Set(candidate.uses.map((u) => u.by))) {
			twinCounts.set(by, (twinCounts.get(by) ?? 0) + 1);
		}
	}
	const updates = (all.decisions?.projects ?? [])
		// Two ecosystems can use one name in the same project. Then the scan does not say which one it means.
		.filter((project) => users.has(project.name) && twinCounts.get(project.name) === 1)
		.flatMap((project) =>
			project.updates
				.filter((u) => u.package === p.name)
				.map((u) => ({
					at: project.name,
					current: u.current,
					latest: u.latest,
					severity: u.severity,
					route: routeLabel(u.route),
					reason: u.reason
				}))
		);
	const homebrew = p.kind === 'brew' || p.kind === 'cask';
	const known = brewUpdates(all.machine);
	const newer = known?.get(p.id);
	return {
		id: p.id,
		name: p.name,
		kind: kindLabel(p.kind),
		description: p.description,
		repository: p.repository,
		verdict: p.verdict,
		technology: technology
			? { name: technology.name, use: technology.use, because: technology.because, verdict: technology.verdict, proposed: technology.proposed }
			: null,
		/** Homebrew lists only what somebody installed by name. */
		byName: homebrew,
		versions: groups,
		projects: [...users].filter((at) => at !== THIS_MAC && at !== 'Homebrew').length,
		findings,
		/** All of them. More than `findings` when the scan does not name the place. */
		found: findingCount(p),
		urgent: p.findings.urgent ?? 0,
		updates,
		homebrew: homebrew ? { checked: known !== null, current: newer?.current ?? '', latest: newer?.latest ?? '' } : null
	};
}

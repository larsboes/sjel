/**
 * What the native apps keep on the device for Projects. One answer holds the list and each project with its updates,
 * findings and tasks, so every project also opens without a connection.
 */
import { ZONE } from '#lib/overview-time.js';
import { finding, placeOf, sources, worstFirst, type Finding } from '#lib/server/overview/copies.js';
import { priorities } from '#lib/server/overview/tasks.js';
import { projectRows, routeLabel, security, type loadAll } from '#lib/server/overview/views.js';
import { isDate, localTime } from '#lib/trips/time.js';

export const SCHEMA = 1;
/** The group of a project that has tasks in the vault and no repository in the snapshots. */
const VAULT = 'Vault';

type All = ReturnType<typeof loadAll>;
type Task = { title: string; url: string; due: string | null; doing: boolean };

/** `Data Kit` in the vault is `own/data-kit` on the disk. */
export const key = (name: string) => name.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');

/** The repository of a project folder in the vault. Null when none or more than one has its name, because a guess could mix two projects. */
export function repository(folder: string, names: string[]): string | null {
	if (names.includes(folder)) return folder;
	const same = names.filter((name) => key(name.split('/').at(-1)!) === key(folder));
	return same.length === 1 ? same[0]! : null;
}

function tasksOf({ tasks }: All, names: string[], now: number): Map<string, Task[]> {
	const today = localTime(now, ZONE).date;
	const found = new Map<string, Task[]>();
	for (const { title, project, href, due, doing } of priorities(tasks?.tasks ?? [], now)) {
		const owner = repository(project, names) ?? project;
		// The page says `Today`. The copy is read on another day too, so it needs the date.
		const task = { title, url: href, due: isDate(due) ? due : due && today, doing };
		const list = found.get(owner);
		if (list) list.push(task);
		else found.set(owner, [task]);
	}
	return found;
}

/** The findings by place. The scan counts more: a package without a technology note is only in the count. */
export function findingsOf({ stack }: All): Map<string, Finding[]> {
	const found = new Map<string, Map<string, Finding>>();
	for (const technology of stack?.technologies ?? [])
		for (const raw of technology.findings) {
			const list = found.get(placeOf(raw)) ?? new Map<string, Finding>();
			found.set(placeOf(raw), list);
			list.set(`${raw.package}\0${raw.version}\0${raw.vuln}`, finding(raw));
		}
	return new Map([...found].map(([name, list]) => [name, [...list.values()].sort(worstFirst)]));
}

/** What the Security page shows beside the projects. */
function decisionsOf(headline: string | undefined, sec: ReturnType<typeof security> | null) {
	if (!sec) return null;
	const { items, fixes, waiting, automatic, reported, urgent, gap } = sec;
	return { headline: headline ?? '', gap, urgent, decisions: items, fixes, waiting, automatic, reported };
}

/** Null for `updates`, `findings` and `tasks` means that nobody knows them. It is never an empty list. */
export function projectsCopy(all: All, now: number) {
	const rows = projectRows(all);
	const names = rows.map(({ name }) => name);
	const tasks = tasksOf(all, names, now);
	const findings = findingsOf(all);
	const sec = all.decisions ? security(all.decisions) : null;
	const measured = sec && all.decisions?.projects ? new Map(sec.projects.map((project) => [project.name, project])) : null;
	const automatic = new Set(['automatic', 'upstream', 'report'].map(routeLabel));

	const repositories = rows.map(({ name, technologies, packages, findings: count }) => {
		const known = findings.get(name) ?? [];
		return {
			name,
			group: name.includes('/') ? name.split('/')[0]! : '',
			technologies,
			packages,
			policy: measured?.get(name)?.policy ?? '',
			updates: measured && (measured.get(name)?.updates ?? []).map((update) => ({ ...update, needs_you: !automatic.has(update.route) })),
			// The scan is joined with a project through its technologies, so without one its findings are not known.
			findings: technologies ? { count: Math.max(count, known.length), items: known } : null,
			tasks: all.tasks && (tasks.get(name) ?? [])
		};
	});
	const others = [...tasks].filter(([name]) => !names.includes(name)).map(([name, list]) => ({
		name, group: VAULT, technologies: 0, packages: 0, policy: '', updates: null, findings: null, tasks: list
	}));
	return {
		schema: SCHEMA,
		saved_at: now,
		sources: sources(all, ['stack', 'stars', 'decisions', 'tasks']),
		security: decisionsOf(all.decisions?.headline, sec),
		/** On this Mac and not in a project, such as a Homebrew package. */
		other_findings: all.stack && [...findings].filter(([place]) => !names.includes(place)).flatMap(([, list]) => list).sort(worstFirst),
		projects: [...repositories, ...others].sort((a, b) => a.name.localeCompare(b.name, 'en'))
	};
}

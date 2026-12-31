import type { Database } from 'bun:sqlite';
import { ZONE } from '#lib/overview-time.js';
import { addDays, localTime } from '#lib/trips/time.js';
import { projectsCopy } from '../../../routes/api/projects/projects.js';
import { decisions } from '../explore/changes.js';
import { fundingReview } from '../finance/scenarios.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { recordTasks, taskPage } from '../overview/tasks.js';
import { loadAll, placePages } from '../overview/views.js';
import { readAllShared } from '../records/store.js';
import { goalsOf } from './views.js';

export function commitments(db: Database, snapshots: SnapshotStore, now = Date.now()) {
	const today = localTime(now, ZONE).date;
	const through = addDays(today, 6);
	const all = loadAll(snapshots, recordTasks(db));
	const copy = projectsCopy(all, now);
	const pages = placePages(all);
	const tasks = new Map(readAllShared(db, 'tasks').map((t) => [taskPage(t.id), t]));
	const goals = goalsOf(db, []).filter((g) => g.status === 'open');
	const byId = new Map(goals.map((goal) => [goal.id, goal]));
	const films = snapshots.get('films');
	const titles = new Map(films.state === 'ok' ? films.data.films.map((f) => ['film:' + f.id, f.title] as const) : []);
	const links = Map.groupBy(decisions(db, false).filter((d) => d.active && d.relation === 'delivery'), (d) => d.from);
	const deadlines = copy.projects.flatMap((p) => (p.tasks ?? []).flatMap((t) => {
		const record = tasks.get(t.url);
		const minutes = record?.fields.minutes;
		const goal = typeof record?.fields.goal === 'string' ? byId.get(record.fields.goal) : undefined;
		const deliveries = (record ? links.get('task:' + record.id) ?? [] : []).flatMap(({ to }) => {
			const title = titles.get(to);
			return title ? [{ title, href: '/explore?at=' + encodeURIComponent(to) }] : [];
		});
		if (!t.due && !deliveries.length) return [];
		return [{ ...t, task: record ? { id: record.id, revision: record.revision } : null, project: p.name, projectURL: Object.hasOwn(pages, p.name) ? pages[p.name] : undefined,
			goal: goal && { name: goal.name, href: '/life/goals/' + encodeURIComponent(goal.id) },
			minutes: typeof minutes === 'number' && minutes > 0 ? minutes : null, deliveries }];
	})).sort((a, b) => (a.due ?? '9999').localeCompare(b.due ?? '9999'));
	const affected = copy.projects.flatMap((p) => p.findings?.count ? [{
		name: p.name, href: pages[p.name], count: p.findings.count,
		issues: p.findings.items.map(({ package: name, version, severity, vuln, urgent }) => ({ name, version, severity, vuln, urgent })),
		due: deadlines.find((d) => d.project === p.name)?.due ?? null
	}] : []);
	const attention = goals.flatMap((g) => {
		const deadline = g.by ? g.by + '-12-31' : null;
		const reason = deadline && deadline < today ? 'Past target year'
			: deadline && deadline <= through ? 'Target year ends this week'
			: g.focus && !g.steps.some((step) => !step.done) ? 'In focus without a next step' : '';
		return reason ? [{ name: g.name, href: '/life/goals/' + encodeURIComponent(g.id), reason, deadline }] : [];
	});
	return { today, through, deadlines, affected, attention,
		funding: fundingReview(db),
		sources: copy.sources, gap: copy.security?.gap, filmDate: films.state === 'ok' ? films.data.generated : null };
}

export type Commitments = ReturnType<typeof commitments>;

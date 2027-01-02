import type { Atlas } from '#lib/atlas/types.js';
import type { Fact, Live, ProbeKind } from '#lib/atlas/live.js';
import { checksOf, isCurrent, isWorking } from '#lib/projects/live.js';
import { counted } from '#lib/ui/text.js';
import type { Activity } from '../activity/schema.js';
import type { health } from '../overview/health.js';
import type { Freshness } from '../overview/views.js';

export interface Measured {
	node: ReturnType<typeof health>;
	/** What the Mac saw last, and when. Null when it never sent anything. */
	activity: { data: Activity; at: number } | null;
	freshness: (snapshot: string) => Freshness | null;
}

/** A node reports every minute. */
const REPORT_MS = 5 * 60_000;
const DAY = 86_400_000;
const slug = (text: string) => text.toLowerCase().replace(/[^a-z0-9]+/g, '-');
const unknown = (text: string, at: number | null = null): Fact => ({ state: 'unknown', text, at });

/** How one thing is. A source that is silent gives "not known", never "fine". */
function measure(probe: string, { node, activity, freshness }: Measured, now: number): Fact {
	const [kind, name = ''] = [probe.split(':')[0] as ProbeKind, probe.slice(probe.indexOf(':') + 1)];
	const report = node?.report && Math.abs(now - node.report.at) < REPORT_MS ? node.report : null;
	const late = unknown('The node sends no report.', node?.report?.at ?? null);
	const asleep = unknown(activity ? 'The Mac is silent. It may sleep.' : 'The Mac has sent nothing yet.', activity?.at ?? null);
	const seen = activity && isCurrent(activity.at, now) ? activity.data : null;

	switch (kind) {
		case 'here': {
			if (!report) return late;
			const { machine, failures, at } = report;
			if (failures) return { state: 'failed', text: counted(failures, 'failed unit'), at };
			const values = [machine?.temperature != null && `${Math.round(machine.temperature)} °C`, machine?.load != null && `load ${machine.load.toFixed(1)}`, machine?.memory && `${Math.round((100 * machine.memory.used) / machine.memory.total)} % memory`];
			return { state: 'ok', text: values.filter(Boolean).join(', ') || 'On', at };
		}
		case 'from': {
			if (name !== 'activity') return unknown('This snapshot does not say where it comes from.');
			return seen ? { state: 'ok', text: 'On', at: activity!.at } : asleep;
		}
		case 'unit': {
			const own = report?.services.find((one) => one.name === name);
			const other = own ?? seen?.nodes.flatMap(({ services }) => services).find((one) => one.name === name);
			if (!other) return report ? unknown('The node does not report this service.', report.at) : late;
			const at = own ? report!.at : activity!.at;
			if (other.state === 'active') return { state: 'ok', text: 'Runs', at };
			return { state: other.state === 'activating' ? 'running' : 'failed', text: other.state === 'activating' ? 'Starts' : other.state === 'failed' ? 'Stopped with a fault' : `Is ${other.state}`, at };
		}
		case 'node': {
			const one = seen?.nodes.find((n) => n.name === name);
			if (!one) return asleep;
			const at = activity!.at;
			if (one.state === 'unknown') return unknown('Does not answer.', at);
			if (one.state === 'off') return one.on_demand ? { state: 'off', text: 'Off. It starts when work needs it.', at } : { state: 'failed', text: 'Off', at };
			const bad = one.failed + one.alerts;
			return bad ? { state: 'failed', text: counted(bad, 'problem'), at } : { state: 'ok', text: 'On', at };
		}
		case 'snapshot': {
			const one = freshness(name);
			if (!one) return unknown('There is no snapshot with this name.');
			if (one.state === 'ok') return { state: 'ok', text: 'Up to date', at: one.at };
			return one.state === 'missing' ? unknown('The Mac has not sent it yet.') : { state: one.state === 'old' ? 'old' : 'failed', text: one.state === 'old' ? 'Waits for the Mac' : 'This app cannot read it', at: one.at };
		}
		case 'daemon':
		case 'job': {
			const one = seen?.jobs.find((job) => job.name === name);
			if (!seen) return asleep;
			const at = activity!.at;
			if (!one) return unknown('The Mac does not report this schedule.', at);
			if (one.state === 'failed') return { state: 'failed', text: `The last run failed${one.exit === null ? '' : ` with ${one.exit}`}`, at };
			if (kind === 'daemon') return one.state === 'running' ? { state: 'ok', text: 'Runs', at } : { state: 'failed', text: 'Does not run', at };
			if (one.state === 'missing') return { state: 'failed', text: 'The schedule is not installed', at };
			return one.state === 'running' ? { state: 'running', text: 'Runs now', at } : { state: 'ok', text: 'The last run was fine', at };
		}
		case 'agent': {
			if (!seen) return asleep;
			const own = seen.repos.flatMap((repo) => repo.agents.filter((one) => one.agent === name && (one.live || isWorking(one, now))).map((one) => ({ ...one, repo: repo.path })));
			const busy = own.filter((one) => isWorking(one, now));
			const at = activity!.at;
			if (busy.length) return { state: 'running', text: busy.length === 1 ? `${busy[0]!.title || 'Works'} · ${busy[0]!.repo}` : `${busy.length} sessions, in ${[...new Set(busy.map(({ repo }) => repo))].join(', ')}`, at };
			return own.length ? { state: 'ok', text: `${counted(own.length, 'session')} ${own.length === 1 ? 'waits' : 'wait'} for you`, at } : { state: 'off', text: 'No open session', at };
		}
		case 'repo': {
			const one = seen?.repos.find(({ path }) => path === name);
			if (!seen) return asleep;
			// The Mac leaves out a repository without a commit for a month.
			if (!one) return { state: 'off', text: 'No work in the last month', at: activity!.at };
			const checks = checksOf(one);
			if (checks === 'failed') return { state: 'failed', text: 'The checks on GitHub failed', at: one.checks!.at };
			const busy = one.agents.filter((agent) => isWorking(agent, now)).length;
			if (busy) return { state: 'running', text: `${counted(busy, 'agent')} at work`, at: activity!.at };
			if (checks === 'running') return { state: 'running', text: 'GitHub checks it', at: one.checks!.at };
			return { state: 'ok', text: one.changed ? `${counted(one.changed, 'open change')}` : 'Everything is committed', at: one.commit?.at ?? null };
		}
		case 'backup': {
			const one = node?.backups.find(({ label }) => slug(label) === name);
			if (!one) return unknown(node ? 'There is no backup with this name.' : 'The node sends no report.');
			if (!one.stamp) return { state: 'failed', text: 'No finished copy', at: null };
			return now - one.stamp > one.days * DAY ? { state: 'old', text: 'The last copy is too old', at: one.stamp } : { state: 'ok', text: 'The last copy is fine', at: one.stamp };
		}
	}
}

/** So the map cannot fall behind in silence: a new schedule, service or repository shows up here until an entry measures it. */
function unmappedOf(atlas: Atlas, { node, activity }: Measured): Live['unmapped'] {
	const asked = new Set(atlas.entities.flatMap((e) => e.live ?? []));
	const units = [node?.report?.services ?? [], ...(activity?.data.nodes.map(({ services }) => services) ?? [])].flat();
	const found = [
		...(activity?.data.jobs.map(({ name }) => ({ kind: 'job' as const, name })) ?? []),
		...units.map(({ name }) => ({ kind: 'unit' as const, name })),
		...(activity?.data.repos.map(({ path }) => ({ kind: 'repo' as const, name: path })) ?? [])
	];
	const known = ({ kind, name }: Live['unmapped'][number]) => asked.has(`${kind}:${name}`) || (kind === 'job' && asked.has(`daemon:${name}`));
	return [...new Map(found.filter((one) => !known(one)).map((one) => [`${one.kind}:${one.name}`, one])).values()];
}

/** Null when no entry of the atlas says how to measure it. Then the page shows the map without a state. */
export function liveOf(atlas: Atlas, measured: Measured, now: number): Live | null {
	const facts = Object.fromEntries(atlas.entities.filter((e) => e.live?.length).map((e) => [e.id, e.live!.map((probe) => measure(probe, measured, now))]));
	return Object.keys(facts).length ? { at: now, facts, unmapped: unmappedOf(atlas, measured) } : null;
}

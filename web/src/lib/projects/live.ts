/** What the activity of the repositories says in words. The browser works it out again each minute, so an old answer never looks current. */
import type { Repository } from '#lib/server/activity/schema.js';
import { formatAge } from '#lib/overview-time.js';

const MINUTE = 60_000;
/** The Mac sends at least every few minutes while it is awake. After this, nobody knows what happens now. */
export const LIVE_FOR = 15 * MINUTE;
/** A session can work without a process that the Mac sees. Then its last sign must be this fresh. */
const SIGN = 15 * MINUTE;
/** The Mac asks again at each run while checks run. An older answer means that GitHub is silent. */
const CHECKING = 30 * MINUTE;

export type Live = { state: 'ok' | 'old' | 'missing' | 'unreadable'; at: number | null; problems: string[] };
type Agent = Repository['agents'][number];
type Sign = Pick<Agent, 'agent' | 'turn' | 'live' | 'at'>;
/** `unknown` is an answer for another commit, or one that is too old. */
export type Checks = NonNullable<Repository['checks']>['state'] | 'unknown';

/** One or more repositories in one line. */
export type Glance = {
	/** When the Mac measured it. */
	measured: number | null;
	agents: Sign[];
	checks: { state: Checks; at: number } | null;
	commit: number | null;
	release: string;
};
export type Fact = { text: string; tone: '' | 'runs' | 'failed' };

export const isCurrent = (measured: number | null, now: number): boolean => measured !== null && Math.abs(now - measured) <= LIVE_FOR;
export const isWorking = ({ turn, live, at }: Sign, now: number): boolean => turn === 'agent' && (live || now - at < SIGN);

export function checksOf({ checks, commit }: Pick<Repository, 'checks' | 'commit'>): Checks | null {
	return checks && (checks.commit === commit?.id ? checks.state : 'unknown');
}
/** Checks that run now. Without a new answer, they can have ended. */
const settled = (state: Checks, at: number, now: number): Checks => (state === 'running' && now - at > CHECKING ? 'unknown' : state);

const WORST: Checks[] = ['failed', 'running', 'unknown', 'missing', 'passed'];
const newest = (times: number[]) => (times.length ? Math.max(...times) : null);

/** Several repositories have passed only when each one with checks did. Null without any of them. */
export function glanceOf(repositories: Repository[], measured: number | null): Glance | null {
	if (!repositories.length) return null;
	const checks = repositories.flatMap((one) => (one.checks ? [{ state: checksOf(one)!, at: one.checks.at }] : []));
	return {
		measured,
		agents: repositories.flatMap(({ agents }) => agents.map(({ agent, turn, live, at }) => ({ agent, turn, live, at }))),
		checks: checks.sort((a, b) => WORST.indexOf(a.state) - WORST.indexOf(b.state))[0] ?? null,
		commit: newest(repositories.flatMap(({ commit }) => commit?.at ?? [])),
		/** Two repositories have no common version. */
		release: repositories.length === 1 ? (repositories[0]!.release?.name ?? '') : ''
	};
}

const NAMES: Record<string, string> = { agy: 'Antigravity' };
export const agentName = (agent: string): string => NAMES[agent] ?? agent.charAt(0).toUpperCase() + agent.slice(1);

function working(agents: Sign[], now: number): Fact[] {
	const busy = agents.filter((one) => isWorking(one, now));
	if (!busy.length) return [];
	const names = [...new Set(busy.map(({ agent }) => agentName(agent)))];
	const text = busy.length === 1 ? `${names[0]} is working` : names.length === 1 ? `${names[0]} is working in ${busy.length} sessions` : `${busy.length} agents are working`;
	return [{ text, tone: 'runs' }];
}

const SAID: Partial<Record<Checks, Fact>> = {
	passed: { text: 'checks passed', tone: '' },
	failed: { text: 'checks failed', tone: 'failed' },
	running: { text: 'checks running', tone: 'runs' }
};
const sentence = (facts: Fact[]): Fact[] => facts.map((fact, i) => (i ? fact : { ...fact, text: fact.text.charAt(0).toUpperCase() + fact.text.slice(1) }));

/** What happens now or needs a look: agents at work, and checks that run or failed. Nothing when the data is old. */
export function happening({ measured, agents, checks }: Glance, now: number): Fact[] {
	if (!isCurrent(measured, now)) return [];
	const state = checks && settled(checks.state, checks.at, now);
	return sentence([...working(agents, now), ...(state === 'running' || state === 'failed' ? [SAID[state]!] : [])]);
}

/** One quiet line. It leaves out what is not known, and what only was true when the data is old. */
export function factsOf({ measured, agents, checks, commit, release }: Glance, now: number): Fact[] {
	const current = isCurrent(measured, now);
	const state = checks && settled(checks.state, checks.at, now);
	const said = state && (current || state !== 'running') ? SAID[state] : undefined;
	return sentence([
		...(current ? working(agents, now) : []),
		...(said ? [said] : []),
		...(release ? [{ text: release, tone: '' } as const] : []),
		...(commit === null ? [] : [{ text: formatAge(commit, now), tone: '' } as const])
	]);
}

/** The sessions with their state in words: who works, who waits for the owner, and the ones that ended. */
export function sessionsOf(agents: Agent[], measured: number | null, now: number) {
	const current = isCurrent(measured, now);
	const rows = agents.map((one) => {
		const works = current && isWorking(one, now);
		const waits = current && !works && one.live && one.turn === 'yours';
		return { ...one, name: agentName(one.agent), works, waits, state: works ? 'is working' : waits ? 'waits for you' : current ? 'has ended' : '' };
	});
	return { open: rows.filter(({ works, waits }) => works || waits).sort((a, b) => Number(b.works) - Number(a.works)), ended: rows.filter(({ works, waits }) => !works && !waits) };
}

/** The checks in words for the page of a project, where a gap also shows. Null for a repository that is not on GitHub. */
export function checksText(repository: Pick<Repository, 'checks' | 'commit'>, now: number): { text: string; state: Checks; note: string } | null {
	const { checks } = repository;
	if (!checks) return null;
	const state = settled(checksOf(repository)!, checks.at, now);
	const asked = `asked ${formatAge(checks.at, now)}`;
	if (state === 'unknown') return { text: 'Checks not known', state, note: `GitHub, last ${asked}` };
	const text = { passed: 'Checks passed', failed: 'Checks failed', running: 'Checks running', missing: 'No result of checks' }[state];
	return { text, state, note: now - checks.at > 2 * CHECKING ? asked : '' };
}

/** What the server tells the queue page. Times are Unix seconds of the server. `null` means unknown. */
export const ACTIONS = ['cancel', 'retry', 'move-up'] as const;
export type Action = (typeof ACTIONS)[number];

export type Node = {
	name: string;
	platform: string;
	/** `on`, `off` or `unknown`. `off` means that it does not answer, which can also be a broken link. */
	state: string;
	sampledAt: number | null;
	/** After this time the figures of the machine are unknown. */
	freshUntil: number;
	threads: number | null;
	load: number | null;
	temperatureC: number | null;
	memoryMb: number | null;
	freeMemoryMb: number | null;
	slots: number | null;
	/** Why the machine takes no new job: a known word or a free line. */
	blocked: string | null;
	game: boolean | null;
	ci: boolean | null;
};

export type Job = {
	id: string;
	project: string;
	kind: string;
	state: string;
	node: string | null;
	platforms: string[];
	needs: string[];
	position: number | null;
	waiting: { node: string; reason: string }[];
	submittedAt: number | null;
	startedAt: number | null;
	endedAt: number | null;
	estimate: { node: string; startAt: number; endAt: number } | null;
	reason: string;
	actions: Action[];
};

export type Limits = { holdC: number; stopC: number };
export type Queue = { expiresAt: number; limits: Limits | null; nodes: Node[]; jobs: Job[] };
export type Report = { checkedAt: number; updatedAt: number; queue: Queue | null } | null;

/** Why an action did not happen. `timeout` and `offline` mean that nobody knows. */
export type Problem = 'changed' | 'unavailable' | 'off' | 'timeout' | 'offline' | 'failed';

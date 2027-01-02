import type { Idea, IdeaContent, IdeaState } from '#lib/server/finance/ideas.js';

export const STATE_NAMES: Record<IdeaState, string> = { looking: 'Looking', planned: 'In the plan', rejected: 'Rejected' };

/** The words of an idea without its address and its date. A new idea has none yet. */
export function contentOf(idea: Idea | null): IdeaContent {
	const { name = '', state = 'looking', theme = '', why = '', against = '', wrong = '', note = '' } = idea ?? {};
	return { name, state, theme, why, against, wrong, note };
}

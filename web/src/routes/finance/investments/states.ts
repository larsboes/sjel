import type { IdeaState } from '#lib/server/finance/ideas.js';

export const STATE_NAMES: Record<IdeaState, string> = { looking: 'Looking', planned: 'In the plan', rejected: 'Rejected' };

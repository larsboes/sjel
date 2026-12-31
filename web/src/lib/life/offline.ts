/** The open goals. With the trip, the only answers with personal data that the service worker stores. */
export const LIFE_COPY = '/api/life/offline';
/** The page that shows them. */
export const LIFE_PAGE = '/life/offline';
export const smallPicture = (id: string) => `/api/life/pictures/${id}?size=small`;

/** Texts are empty and `by` is null when they are not set. */
export type OfflineGoal = { id: string; name: string; picture: string; area: string; why: string; done_when: string; focus: boolean; by: number | null; steps: string[] };
export type LifeCopy = { schema: 1; saved_at: number; goals: OfflineGoal[] };

/** A page must understand the whole copy before it replaces a usable one. */
export function decodeLife(value: unknown): LifeCopy | null {
	const copy = value as Partial<LifeCopy> | null;
	if (copy?.schema !== 1 || !Number.isSafeInteger(copy.saved_at) || copy.saved_at! < 0 || !Array.isArray(copy.goals)) return null;
	const isGoal = (goal: Partial<OfflineGoal> | null) =>
		!!goal && [goal.id, goal.name, goal.picture, goal.area, goal.why, goal.done_when].every((text) => typeof text === 'string') &&
		(goal.by === null || Number.isInteger(goal.by)) && Array.isArray(goal.steps) && goal.steps.every((step) => typeof step === 'string');
	return copy.goals.every(isGoal) ? (copy as LifeCopy) : null;
}
export const picturesOf = ({ goals }: LifeCopy) => [...new Set(goals.map(({ picture }) => picture).filter(Boolean))].map(smallPicture);

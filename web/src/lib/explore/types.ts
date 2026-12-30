import type { Relation } from './relations.js';

export type ExploreNode = {
	id: string;
	kind: string;
	label: string;
	detail: string;
	href?: string;
	lat?: number;
	lon?: number;
	start?: string;
	end?: string;
	status?: string;
	sample?: boolean;
	findings?: number;
	urgent?: boolean;
	group?: string;
	/** What a place is for: somewhere to sleep, or the own home. The map gives these their own layer. */
	use?: 'stay' | 'home';
};
export type ExploreLink = {
	from: string;
	to: string;
	relation: Relation;
	label: string;
	day?: string;
	order?: number;
	inferred?: boolean;
	source?: string;
};
export type Suggestion = { from: string; to: string; relation: 'film'; reason: string };
export type ExploreData = { suggestions?: Suggestion[]; schema: number; saved_at: number; nodes: ExploreNode[]; links: ExploreLink[] };

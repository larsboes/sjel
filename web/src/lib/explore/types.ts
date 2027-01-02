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
	/** Picture ID served by `/api/life/pictures/<id>` (e.g. trip cover). */
	picture?: string;
	sample?: boolean;
	findings?: number;
	urgent?: boolean;
	group?: string;
	/** Names in the list of templates that the inventory does not have. */
	unknown?: string[];
	/** What a place is for: somewhere to sleep, or the own home. The map gives these their own layer. */
	use?: 'stay' | 'home';
	/** The choices and days that the actions of the record read. Without it the record offers none. */
	state?: Record<string, string>;
};
export type ExploreLink = {
	from: string;
	to: string;
	relation: Relation;
	label: string;
	/** What is installed there. More than one version of a package is a list with commas. */
	version?: string;
	day?: string;
	order?: number;
	inferred?: boolean;
	source?: string;
};
export type Suggestion = { from: string; to: string; relation: 'film'; reason: string };
export type ExploreData = { suggestions?: Suggestion[]; schema: number; saved_at: number; nodes: ExploreNode[]; links: ExploreLink[] };

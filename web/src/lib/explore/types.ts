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
	findings?: number;
	urgent?: boolean;
	group?: string;
};
export type ExploreLink = {
	from: string;
	to: string;
	relation: string;
	label: string;
	day?: string;
	order?: number;
	inferred?: boolean;
	source?: string;
};
export type ExploreData = { schema: number; saved_at: number; nodes: ExploreNode[]; links: ExploreLink[] };

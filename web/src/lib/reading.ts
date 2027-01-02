/** The paste preview and the server identify a link the same way. Keep its original address for opening. */
export type ReadingLink = { url: string; key: string; kind: 'tool' | 'paper' | 'article' | 'reel' };

/** The parts of the Reading page. What I chose to read comes first. Reels and the bookmarks of a browser are large, older collections. */
export const READING_GROUPS = ['links', 'reels', 'bookmarks'] as const;
export type ReadingGroup = (typeof READING_GROUPS)[number];
/** A bookmark that I also saved in another way is no longer only a bookmark. */
export const readingGroup = ({ kind, captures }: { kind: ReadingLink['kind']; captures: { source: string }[] }): ReadingGroup =>
	kind === 'reel' ? 'reels' : captures.every((c) => c.source === 'Bookmarks') ? 'bookmarks' : 'links';
/** Explore and the comparison of tools leave the two collections out until I keep an entry. Otherwise they would hide the rest. */
export const isLoose = (fields: Parameters<typeof readingGroup>[0] & { status: string }) => readingGroup(fields) !== 'links' && fields.status !== 'kept';

/** When the sender has no title, leave queries and trackers out of the list and the graph. */
export function readingTitle({ url, key }: ReadingLink) {
	const address = new URL(url);
	return key.startsWith('url:') ? (address.hostname + address.pathname).slice(0, 150) : key.replace(/^github:/, '').replace(/^instagram:/, 'Reel ');
}

const privateParam = /(?:^|[-_])(?:key|apikey|token|password|credential|signature|sig|auth|secret|jwt)$/i;
const tracking = /^(?:utm_.+|fbclid|gclid|msclkid|mc_cid|mc_eid)$/i;
const arxiv = /^(?:\d{4}\.\d{4,5}|[a-z.-]+\/\d{7})(?:v\d+)?$/i;

export function readingLink(input: string): ReadingLink | null {
	const url = input.trim();
	if (url.length > 2000 || !/^https?:\/\//i.test(url) || /[\s\\]/.test(url)) return null;
	let link: URL;
	try {
		link = new URL(url);
	} catch {
		return null;
	}
	// Capture never resolves or fetches a host. Skip literal IPs and obvious private links.
	const host = link.hostname.replace(/\.$/, '');
	if (link.username || link.password || !host.includes('.') || /^\d+(?:\.\d+){3}$/.test(host)
		|| /\.(?:local|localhost|internal|lan|home\.arpa|ts\.net)$/.test(host)) return null;
	for (const params of [link.searchParams, new URLSearchParams(link.hash.slice(1))])
		for (const name of params.keys()) if (privateParam.test(name)) return null;
	for (const name of [...link.searchParams.keys()]) if (tracking.test(name)) link.searchParams.delete(name);

	const path = link.pathname.replace(/\/$/, '');
	const github = !link.port && /^(?:www\.)?github\.com$/.test(host);
	const repo = github && /^\/([\w-]+\/[\w.-]+)$/.exec(path.replace(/\.git$/i, ''));
	if (repo) return { url, kind: 'tool', key: 'github:' + repo[1]!.toLowerCase() };

	const doi = !link.port && /^(?:dx\.)?doi\.org$/.test(host) && /^\/(10\.\d{4,9}\/.+)$/i.exec(path)?.[1]?.toLowerCase();
	const paper = doi && doi.startsWith('10.48550/arxiv.')
		? doi.slice('10.48550/arxiv.'.length)
		: !link.port && /^(?:www\.|export\.)?arxiv\.org$/.test(host) && /^\/(?:abs|pdf|html)\/(.+)$/i.exec(path)?.[1]?.replace(/\.pdf$/i, '');
	if (paper && arxiv.test(paper)) return { url, kind: 'paper', key: 'arxiv:' + paper.toLowerCase().replace(/v\d+$/, '') };
	if (doi) return { url, kind: 'paper', key: 'doi:' + doi };
	const reel = !link.port && /^(?:www\.)?instagram\.com$/.test(host) && /^\/(?:[\w.]+\/)?(?:reels?|p)\/([\w-]+)$/.exec(path)?.[1];
	if (reel) return { url, kind: 'reel', key: 'instagram:' + reel };
	// Serialize consistently even when no tracker was removed (e.g. a space written as %20 or +).
	link.search = link.searchParams.toString();
	return { url, kind: 'article', key: 'url:' + link.href };
}

/** Compare a saved link with the inventory. No network calls, verdict changes or graph writes. */
import { plain } from '#lib/records/list.js';
import { graph, nodeId } from '../map/map.js';
import type { Stack, Stars } from '../overview/schemas.js';
import { THIS_MAC } from '../overview/views.js';
import type { Reading } from '../records/reading.js';
import type { Details } from './metadata.js';

type Sources = { stack: Stack | null; stars: Stars | null };
type ReadingMetadata = Partial<Details>;

export type ReadingMatch = {
	id: string; name: string; node: string; href: string; evidence: string[];
	projects: string[]; installed: string; findings: number | null; urgent: boolean;
	verdict: string; proposed: boolean; use: string; because: string; area: string;
	repository: string; language: string; license: string; pushed_at: string;
	archived: boolean | null; starred: boolean; radar: string;
};
export type ReadingComparison = {
	known: ReadingMatch | null; alternatives: ReadingMatch[]; trial: string; differences: string[];
	area: string; stackAt: string; starsAt: string;
};

const common = new Set(`about all alternative and app are based best better build can code command compare data development easy fast first for free from
	github has how into its just language library like mac made more new now one open package project read repository simple software source than
	that the their this tool tools use using web what when which with without written you your`.split(/\s+/));
const subject = (word: string) => word.replace(/^(format|lint|test|render|index|search|edit|deploy|monitor)(?:t?ers?|t?ing|ors?|ment|s)?$/, '$1');
const jobs = new Set(['format', 'lint', 'render', 'deploy', 'monitor']);
const words = (value: string) => new Set(plain(value).split(/[^\p{L}\p{N}]+/u)
	.filter((word) => word.length > 2 && !common.has(word) && !/^\d+$/.test(word)).map(subject));
const usage = (match: ReadingMatch) => match.projects.length ? 3 : match.installed ? 2 : match.starred ? 1 : 0;
const unique = (values: string[]) => [...new Set(values)];

function evaluate(record: Reading, metadata: ReadingMetadata | null, known: ReadingMatch | null, other?: ReadingMatch) {
	const differences: string[] = [];
	if (!other) return { differences, trial: '' };
	const candidate = known?.name || record.fields.key.slice('github:'.length);
	if (record.fields.kind !== 'tool') {
		return { differences, trial: `Does the approach apply to ${other.name}? Test it on an example${other.projects[0] ? ' from ' + other.projects[0] : ''} and compare the results.` };
	}
	const license = metadata?.license || known?.license, language = metadata?.language || known?.language;
	if (license && other.license && license !== other.license)
		differences.push(`${candidate} lists ${license}. ${other.name} lists ${other.license}. Review the licence before switching.`);
	if (language && other.language && language !== other.language)
		differences.push(`Primary languages differ (${language} and ${other.language}). Check support for your files separately.`);
	const archived = metadata?.archived ?? known?.archived;
	if (archived) differences.push(`${candidate} is archived. Check for a maintained version first.`);
	if (other.projects.length)
		differences.push(`${other.projects.length === 1 ? 'One project uses' : other.projects.length + ' projects use'} ${other.name}. Start with ${other.projects[0]}.`);
	const task = words([record.name, record.fields.reason, metadata?.description, other.use].join(' '));
	const check = task.has('format') || task.has('lint') ? 'Compare changed lines, diagnostics and runtime.' : 'Compare results, setup changes and runtime.';
	if (!other.projects.length) differences.push(other.installed
		? `${other.name} is installed. No project use is recorded.`
		: `No project or installation is recorded for ${other.name}.`);
	const trial = other.projects.length
		? `${check} Include the cost of switching. Keep ${other.name} unless ${candidate} solves a specific gap.`
		: `Do ${candidate} and ${other.name} solve the same problem? If so, try one example in both. ${check}`;
	return { differences, trial };
}

/** The map already folds package uses into their technology. Keep the same IDs for confirmed links. */
export function readingCatalog({ stack, stars }: Sources) {
	const { nodes, edges } = graph({ stack, stars });
	const technologies = new Map(stack?.technologies.map((t) => [nodeId('technology', t.name), t]));
	const packages = new Map(stars?.packages.map((p) => [nodeId('package', p.id), p]));
	const places = Map.groupBy(edges.filter((e) => e.relation === 'uses'), (e) => e.to);
	const included = new Map(edges.filter((e) => e.relation === 'includes').map((e) => [e.to, e.from]));
	const byRepository = new Map<string, string>();
	const repositories = new Map(stars?.repositories.map((repo) => [plain(repo.name), repo]));
	const linked = Map.groupBy(edges.filter((e) => e.relation === 'includes'), (e) => e.from);
	// A monorepo can own several packages. Never attribute all of them to the last package in the list.
	const owners = Map.groupBy([...packages].filter(([, p]) => p.repository), ([, p]) => plain(p.repository));
	for (const [slug, group] of owners) {
		const ids = unique(group.map(([id]) => included.get(id) ?? id));
		if (ids.length === 1) byRepository.set(slug, ids[0]!);
	}
	for (const [slug, repo] of repositories) {
		const tech = nodeId('technology', repo.technology);
		byRepository.set(slug, technologies.has(tech) ? tech : byRepository.get(slug) ?? 'github:' + slug);
	}
	const repoGroups = Map.groupBy([...byRepository], ([, id]) => id);

	const entries = new Map<string, ReadingMatch>();
	const topics = new Map<string, Set<string>>();
	const terms = new Map<string, Set<string>>();
	const aliases = new Map<string, Set<string>>();
	const instead = new Map<string, Set<string>>();
	const phrases = new Map<string, Set<string>>();
	const cited = new Map<string, Set<string>>();
	const index = (list: Map<string, Set<string>>, key: string, id: string) => {
		if (!list.has(key)) list.set(key, new Set());
		list.get(key)!.add(id);
	};
	function facts(slug: string) {
		const repo = repositories.get(slug);
		return {
			repository: repo?.name ?? slug, starred: Boolean(repo?.starred_at), radar: repo?.radar ?? '',
			license: repo?.license ?? '', language: repo?.language ?? '', archived: repo?.archived ?? null, pushed_at: repo?.pushed ?? ''
		};
	}
	function add(id: string, name: string, node = '', findings: number | null = null, urgent = false) {
		const t = technologies.get(id), pkg = packages.get(id);
		const repos = repoGroups.get(id) ?? [];
		const slug = repos.length === 1 ? repos[0]![0] : '';
		const repo = repositories.get(slug);
		const uses = places.get(id) ?? [];
		const mac = uses.find((e) => e.from === nodeId('mac', THIS_MAC));
		const projects = unique([...uses.filter((e) => e.from.startsWith('project:')).map((e) => e.from.slice('project:'.length)),
			...(repo?.uses.map((u) => u.by).filter((by) => by !== THIS_MAC) ?? [])]).sort();
		const item: ReadingMatch = {
			id, name, node, href: node ? '/map?at=' + encodeURIComponent(node) : '/tools/repositories?q=' + encodeURIComponent(name),
			evidence: [], projects, installed: t?.installed || mac?.version || (mac || repo?.uses.some((u) => u.by === THIS_MAC) ? THIS_MAC : ''),
			findings, urgent, verdict: t?.verdict ?? pkg?.verdict ?? repo?.verdict ?? '', proposed: t?.proposed ?? false,
			area: t?.area ?? '', use: t?.use || pkg?.description || repo?.description || '', because: t?.because ?? '', ...facts(slug)
		};
		entries.set(id, item);
		const names = [name, ...(linked.get(id) ?? []).map((e) => packages.get(e.to)!.name), ...repos.map(([key]) => key.split('/')[1]!)];
		for (const alias of names) if (alias) index(aliases, plain(alias), id);
		for (const r of t?.instead_of ?? []) index(instead, plain(r.name), id);
		for (const link of t?.links ?? []) index(cited, link, id);
		const purpose = words([item.use, item.area, repo?.description, ...(repo?.topics ?? [])].join(' '));
		topics.set(id, purpose);
		for (const word of purpose) index(terms, word, id);
	}
	for (const n of nodes) if ((n.kind === 'technology' || n.kind === 'package') && !included.has(n.id))
		add(n.id, n.label, n.id, n.findings, n.urgent);
	for (const [slug, id] of byRepository) if (!entries.has(id)) add(id, repositories.get(slug)?.name ?? slug);
	for (const name of [...aliases.keys(), ...instead.keys()]) if (name.includes(' ')) index(phrases, name.split(' ')[0]!, name);

	/** An exact repository match is a fact. Everything else is reviewable evidence, including a mention in a paper. */
	function compare(record: Reading, metadata: ReadingMetadata | null = null, chosen = '', ignored: ReadonlySet<string> = new Set()): ReadingComparison {
		const { key, url, captures } = record.fields;
		const slug = key.startsWith('github:') ? plain(key.slice(7)) : '';
		const exact = entries.get(byRepository.get(slug) ?? '');
		const known = exact ? { ...exact, ...facts(slug), evidence: [`Repository matches ${repositories.get(slug)?.name ?? slug}`] } : null;
		const candidates = new Map<ReadingMatch, { score: number; priority: number; evidence: string[] }>();
		function suggest(id: string, points: number, evidence: string) {
			const item = entries.get(id);
			if (!item || item === exact || (id !== chosen && ignored.has(id))) return;
			const rank = candidates.get(item) ?? { score: 0, priority: Math.max(usage(item), 1), evidence: [] };
			if (rank.evidence.includes(evidence)) return;
			// A choice, citation or listed alternative outranks any number of weak clues.
			if (points >= 80) rank.priority = 4;
			rank.score += points;
			rank.evidence.push(evidence);
			candidates.set(item, rank);
		}
		if (chosen) suggest(chosen, Infinity, 'Selected for comparison');
		for (const id of cited.get(url) ?? []) suggest(id, 90, 'This link is cited in the technology note');
		const link = new URL(url);
		const reference = /^(?:www\.)?github\.com$/.test(link.hostname) && link.pathname.match(/^\/([^/]+\/[^/]+)\//);
		if (!slug && reference) {
			const id = byRepository.get(plain(reference[1]!));
			if (id) suggest(id, 90, `Page in ${reference[1]}`);
		}
		const path = record.fields.kind === 'article' && !reference ? link.pathname.replace(/[-_/]/g, ' ') : '';
		const text = [path, record.name, record.fields.reason, ...captures.flatMap((c) => [c.name, c.reason]), metadata?.description, ...(metadata?.topics ?? [])].join(' ');
		const title = plain(text.replace(/https?:\/\/\S+/gi, ''));
		const tokens = title.match(/[\p{L}\p{N}_+.#/-]+/gu)?.map((word) => word.replace(/\.$/, '')) ?? [];
		const labels = new Set<string>();
		const mentioned = new Set<string>();
		// Prefer a complete tool name over a coincidental match on its first word.
		for (let i = 0; i < tokens.length; i++) {
			const token = tokens[i]!;
			let label = token;
			for (const phrase of phrases.get(token) ?? []) {
				const parts = phrase.split(' ');
				if (phrase.length > label.length && parts.every((word, j) => word === tokens[i + j])) label = phrase;
			}
			labels.add(label);
			if (aliases.has(label)) for (const word of words(label)) mentioned.add(word);
			i += label.split(' ').length - 1;
		}
		if (slug) labels.add(slug.split('/')[1]!);
		if (known) labels.add(plain(known.name));
		for (const label of labels) {
			if (label.length < 2 || common.has(label)) continue;
			for (const id of aliases.get(label) ?? []) suggest(id, 50, `Name matches “${label}”`);
			for (const id of instead.get(label) ?? []) {
				const ref = technologies.get(id)?.instead_of.find((r) => plain(r.name) === label);
				suggest(id, ref?.inferred ? 35 : 80, `${ref?.inferred ? 'Suggested' : 'Listed'} alternative to ${ref?.name}`);
			}
		}
		for (const r of technologies.get(known?.id ?? '')?.instead_of ?? [])
			suggest(nodeId('technology', r.name), r.inferred ? 35 : 80, `${known!.name} lists ${r.name} as ${r.inferred ? 'a possible' : 'an'} alternative`);

		const related = new Map<string, string[]>();
		for (const word of new Set([...words(title), ...(topics.get(known?.id ?? '') ?? [])])) {
			// A description mentioning the same tool does not establish a shared task.
			if (mentioned.has(word)) continue;
			for (const id of terms.get(word) ?? []) {
				const shared = related.get(id) ?? [];
				shared.push(word);
				related.set(id, shared);
			}
		}
		// A name in a description can identify a star and still leave room for a tool used at work.
		const direct = candidates.size > 0;
		const project = [...candidates.keys()].some((item) => item.projects.length);
		for (const [id, shared] of related) {
			// A generic term like “actions” does not establish a common job. Prefer named tools.
			const item = entries.get(id)!;
			if (!candidates.has(item) && (project || (direct && usage(item) < 2) || (shared.length < 2 && !jobs.has(shared[0]!)))) continue;
			const score = shared.reduce((n, w) => n + Math.log2(1 + entries.size / terms.get(w)!.size), 0);
			suggest(id, Math.min(score, 30), `Shared terms: ${shared.slice(0, 4).join(', ')}`);
		}
		for (const item of candidates.keys()) {
			const overlap = item.projects.filter((p) => known?.projects.includes(p));
			if (overlap.length) suggest(item.id, 5, `Used together in ${overlap.slice(0, 3).join(', ')}`);
		}
		const alternatives = [...candidates].sort(([a, x], [b, y]) =>
			y.priority - x.priority || y.score - x.score || a.name.localeCompare(b.name))
			.slice(0, 3).map(([m, rank]) => ({ ...m, evidence: rank.evidence }));
		return {
			known, alternatives, area: known?.area || alternatives[0]?.area || '', stackAt: stack?.generated ?? '', starsAt: stars?.generated ?? '',
			...evaluate(record, metadata, known, alternatives[0])
		};
	}
	const options = [...entries.values()].sort((a, b) => usage(b) - usage(a) || a.name.localeCompare(b.name))
		.map((item) => ({ id: item.id, name: item.name, node: item.node, area: item.area,
			usage: ['', 'Starred', 'Installed', 'Used in projects'][usage(item)] }));
	return { options, compare, byRepository };
}

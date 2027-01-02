/**
 * Open tasks and ideas that may be about the same thing. It is a hint for the owner, so nothing merges by itself.
 * The server asks for its pages and for the native apps, and the form of a new task asks while the owner types.
 */
type Named = { id: string; name: string };

/** Words that say what to do or nothing at all. Two tasks that share only these have nothing in common. */
const COMMON = new Set(
	`about after again and ask back before book buy call cancel change check choose clean clear compare create decide edit fill find finish fix for from get give
	how improve into learn look make more new old open order plan prepare read repair replace rewrite sell send set some start take test the then this try update
	use watch what when with write your
	alle alte alten anrufen aus bei bestellen buchen das dem den der die ein eine einen finden fragen fuer holen kaufen lesen machen mal mit nach neue neuen noch
	pruefen schauen schicken schreiben selber suchen und verkaufen vom von vorbereiten wegen zum zur`
		.split(/\s+/)
);
const ENOUGH = 0.6;
const MOST = 3;
/** From this length on, a word also matches a longer one that starts with it, such as `photo` and `photos`. */
const LONG = 5;

/** The words of a name that carry its topic. A number is a year or an amount, and tasks repeat with another one. */
function topics(name: string): string[] {
	const plain = name.toLowerCase().replace(/ä/g, 'ae').replace(/ö/g, 'oe').replace(/ü/g, 'ue').replace(/ß/g, 'ss').normalize('NFD').replace(/\p{M}/gu, '');
	return [...new Set(plain.split(/[^\p{L}\p{N}]+/u).filter((word) => word.length > 2 && !/^\d+$/.test(word) && !COMMON.has(word)))];
}
const same = (a: string, b: string) => a === b || (Math.min(a.length, b.length) >= LONG && (a.startsWith(b) || b.startsWith(a)));

type Found = Named & { score: number };
const best = (found: Found[]) => found.sort((a, b) => b.score - a.score || a.name.localeCompare(b.name, 'en')).slice(0, MOST);

/** The tasks with the words of their names, and how much two of them have in common, from 0 to 1. */
function compared(tasks: Named[]) {
	const open = tasks.map(({ id, name }) => ({ id, name, words: topics(name) })).filter(({ words }) => words.length);
	const uses = new Map<string, number>();
	for (const { words } of open) for (const word of words) uses.set(word, (uses.get(word) ?? 0) + 1);
	/** A word in many tasks, such as the name of an app, says little. */
	const weights = new Map<string, number>();
	for (const [word, count] of uses) weights.set(word, Math.log(1 + open.length / count));
	const prepared = open.map(({ id, name, words }) => {
		const wordSet = new Set(words);
		let total = 0;
		for (const word of words) total += weights.get(word)!;
		return { id, name, words, wordSet, total };
	});
	type Prepared = (typeof prepared)[number];
	const sharedWeight = (from: Prepared, against: Prepared) => {
		let total = 0;
		for (const word of from.words) {
			if (against.wordSet.has(word) || (word.length >= LONG && against.words.some((other) => same(word, other))))
				total += weights.get(word)!;
		}
		return total;
	};
	return { prepared, score: (a: Prepared, b: Prepared) => (sharedWeight(a, b) + sharedWeight(b, a)) / (a.total + b.total) };
}

const isOpen = ({ fields }: { fields: Record<string, unknown> }) => !['done', 'cancelled'].includes(String(fields.status ?? 'open'));

/** For each task the IDs of the most similar ones, the best first. A task without one is not in the answer. */
export function similarTasks(records: (Named & { fields: Record<string, unknown> })[]): Record<string, string[]> {
	const { prepared, score } = compared(records.filter(isOpen));
	const found = new Map<string, Found[]>(prepared.map(({ id }) => [id, []]));
	for (let i = 0; i < prepared.length; i++) {
		const a = prepared[i]!;
		for (let j = i + 1; j < prepared.length; j++) {
			const b = prepared[j]!;
			const both = score(a, b);
			if (both < ENOUGH) continue;
			found.get(a.id)!.push({ id: b.id, name: b.name, score: both });
			found.get(b.id)!.push({ id: a.id, name: a.name, score: both });
		}
	}
	return Object.fromEntries([...found].filter(([, list]) => list.length).map(([id, list]) => [id, best(list).map((one) => one.id)]));
}

/** The IDs of the most similar tasks for the one with this ID, without comparing all the others with each other. */
function nearest(id: string, tasks: Named[]): string[] {
	const { prepared, score } = compared(tasks);
	const task = prepared.find((one) => one.id === id);
	if (!task) return [];
	const found = prepared.filter((one) => one !== task).map((one) => ({ id: one.id, name: one.name, score: score(task, one) }));
	return best(found.filter((one) => one.score >= ENOUGH)).map((one) => one.id);
}

/** What `similarTasks` says for one task. */
export const similarOf = (id: string, records: Parameters<typeof similarTasks>[0]): string[] => nearest(id, records.filter(isOpen));

/** The open `tasks` that a new one with this name may repeat, the best first. */
export function similarTo<T extends Named>(name: string, tasks: T[]): T[] {
	const byId = new Map(tasks.map((task) => [task.id, task]));
	return nearest('', [{ id: '', name }, ...tasks]).map((id) => byId.get(id)!);
}

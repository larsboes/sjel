/**
 * Open tasks and ideas that may be about the same thing. It is a hint for the owner, so nothing merges by itself.
 * The pages and the native apps show this one answer.
 */
import type { SharedRecord } from '../records/store.js';
import { taskPage } from './tasks.js';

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

/** For each task the IDs of the most similar ones, the best first. A task without one is not in the answer. */
export function similarTasks(records: SharedRecord[]): Record<string, string[]> {
	const open = records
		.filter(({ fields }) => !['done', 'cancelled'].includes(String(fields.status ?? 'open')))
		.map(({ id, name }) => ({ id, name, words: topics(name) }))
		.filter(({ words }) => words.length);
	const uses = new Map<string, number>();
	for (const { words } of open) for (const word of words) uses.set(word, (uses.get(word) ?? 0) + 1);
	/** A word in many tasks, such as the name of an app, says little. */
	const weight = (word: string) => Math.log(1 + open.length / uses.get(word)!);
	const sum = (words: string[]) => words.reduce((total, word) => total + weight(word), 0);
	const found = new Map<string, { id: string; name: string; score: number }[]>();
	const add = (to: string, id: string, name: string, score: number) => void found.set(to, [...(found.get(to) ?? []), { id, name, score }]);
	for (const [i, a] of open.entries())
		for (const b of open.slice(i + 1)) {
			const shared = sum(a.words.filter((word) => b.words.some((other) => same(word, other)))) + sum(b.words.filter((word) => a.words.some((other) => same(word, other))));
			const score = shared / (sum(a.words) + sum(b.words));
			if (score < ENOUGH) continue;
			add(a.id, b.id, b.name, score);
			add(b.id, a.id, a.name, score);
		}
	return Object.fromEntries([...found].map(([id, list]) => [id, list.sort((a, b) => b.score - a.score || a.name.localeCompare(b.name, 'en')).slice(0, MOST).map((one) => one.id)]));
}

/** The same for a page: the names and addresses of the similar ones. */
export function similarLinks(records: SharedRecord[]): Record<string, { title: string; href: string }[]> {
	const names = new Map(records.map(({ id, name }) => [id, name]));
	return Object.fromEntries(Object.entries(similarTasks(records)).map(([id, others]) => [id, others.map((other) => ({ title: names.get(other)!, href: taskPage(other) }))]));
}

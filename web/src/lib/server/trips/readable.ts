/**
 * One trip as Markdown, for a person. It walks through the plan and prints what it finds, so a field that a newer
 * release added is in the file too. The JSON of the export is the complete copy.
 */
import type { Database } from 'bun:sqlite';
import { formatMoney, isCurrency } from '#lib/trips/money.js';
import type { ExportedTrip, TripsExport } from './export.js';
import { readOriginal, readTrip } from './service.js';

type Fields = Record<string, unknown>;
const isObject = (value: unknown): value is Fields => typeof value === 'object' && value !== null && !Array.isArray(value);
const isEmpty = (value: unknown) =>
	value === null || value === '' || value === undefined || (Array.isArray(value) ? !value.length : isObject(value) && !Object.keys(value).length);

/** They say nothing to a reader. */
const HIDDEN = ['id', 'format', 'origin'];
/** In these fields a text is the ID of another part of the plan. */
const REFERENCE = /(_ids?|^custom_kind|^on|^order|^hidden)$/;
const label = (key: string) => {
	const words = key.replace(/_(minor|ids?)$/, '').replaceAll('_', ' ');
	return words.charAt(0).toUpperCase() + words.slice(1);
};
const heading = (level: number, text: string) => ['', `${'#'.repeat(Math.min(level, 6))} ${text.replace(/\s+/g, ' ')}`, ''];
/** As a quote, a heading or a rule in the text cannot break the file. */
const quote = (text: string) => ['', ...text.trimEnd().split(/\r?\n/).map((line) => `> ${line}`.trimEnd()), ''];

/** The names of all parts of a plan by their ID. */
function namesIn(value: unknown, names = new Map<string, string>()): Map<string, string> {
	if (Array.isArray(value)) for (const entry of value) namesIn(entry, names);
	else if (isObject(value)) {
		const name = [value.title, value.name, value.text].find((v) => typeof v === 'string' && v);
		if (typeof value.id === 'string' && name) names.set(value.id, name as string);
		for (const entry of Object.values(value)) namesIn(entry, names);
	}
	return names;
}

function linesOf(plan: Fields, places: Map<string, string>): string[] {
	const parts = namesIn(plan);
	const scalar = (key: string, value: unknown, of: Fields): string => {
		if (typeof value === 'boolean') return value ? 'Yes' : 'No';
		if (key.endsWith('_minor') && typeof value === 'number' && isCurrency(of.currency)) return formatMoney(value, of.currency);
		const text = String(value);
		return places.get(text) ?? (REFERENCE.test(key) ? parts.get(text) : undefined) ?? text;
	};
	const walk = (of: Fields, level: number, shown: string[] = []): string[] => {
		const [short, long]: [string[], string[]] = [[], []];
		for (const [key, value] of Object.entries(of)) {
			const own = parts.get(key);
			// A false is noise, but not in a field that the owner added.
			if (HIDDEN.includes(key) || shown.includes(key) || isEmpty(value) || (value === false && !own)) continue;
			const name = own ?? label(key);
			if (isObject(value)) long.push(...heading(level, name), ...walk(value, level + 1));
			else if (Array.isArray(value) && value.some(isObject)) {
				long.push(...heading(level, name));
				for (const [i, entry] of value.entries()) {
					if (!isObject(entry)) {
						long.push(`- ${scalar(key, entry, of)}`);
						continue;
					}
					const title = ['title', 'name', 'text', 'place_id'].find((k) => typeof entry[k] === 'string' && entry[k] && !String(entry[k]).includes('\n'));
					const used = ['date', ...(title ? [title] : [])].filter((k) => !isEmpty(entry[k]));
					const words = used.map((k) => scalar(k, entry[k], entry));
					long.push(...heading(level + 1, words.join(' · ') || `${name} ${i + 1}`), ...walk(entry, level + 2, used));
				}
			} else if (Array.isArray(value)) short.push(`- **${name}:** ${value.map((v) => scalar(key, v, of)).join(', ')}`);
			else {
				const text = scalar(key, value, of);
				if (text.includes('\n')) long.unshift(`**${name}:**`, ...quote(text));
				else short.push(`- **${name}:** ${text}`);
			}
		}
		return [...short, '', ...long];
	};
	return walk(plan, 2, ['title']);
}

function tripFile(db: Database, trip: ExportedTrip, all: TripsExport, places: Map<string, string>): { title: string; start: unknown; text: string } {
	const last = trip.revisions.at(-1);
	const fromNote = trip.record !== null && (all.owner === 'vault' || !last);
	const plan = fromNote || !last ? (readTrip(db, trip.id).plan as unknown as Fields) : last.plan;
	const title = typeof plan.title === 'string' && plan.title ? plan.title : 'Trip without a name';
	const state = fromNote || !last ? 'The plan is what the note in the vault says.' : `Revision ${last.revision}, saved ${last.saved_at}.`;
	const lines = [`# ${title.replace(/\s+/g, ' ')}`, '', `${state} \`trips.json\` has every revision and all fields.`];
	if (trip.deleted_at !== null) lines.push('', `**Deleted in the app:** ${trip.deleted_at}`);
	lines.push('', ...linesOf(plan, places));
	if (trip.packing.length) {
		lines.push(...heading(2, 'Packing'));
		const items = new Map(all.items.map((item) => [item.id, item.name]));
		for (const line of trip.packing) lines.push(`- [${line.packed ? 'x' : ' '}] ${line.count} × ${line.item_id === null ? line.name : (items.get(line.item_id as string) ?? 'An item that is missing')}`);
	}
	const original = readOriginal(db, trip.id);
	if (original) {
		lines.push(...heading(2, 'Original notes from the vault'));
		for (const part of original.parts) {
			lines.push(...heading(3, part.title), ...part.fields.map((f) => `- **${f.name}:** ${f.value}`));
			if (part.text.trim()) lines.push(...quote(part.text));
		}
	}
	return { title, start: plan.start, text: `${lines.join('\n').replace(/\n{3,}/g, '\n\n').trimEnd()}\n` };
}

/** `trips.json` and one Markdown file for each trip. */
export function exportFiles(db: Database, all: TripsExport): { name: string; text: string }[] {
	const places = new Map(
		all.places.map(({ id, name, coordinates }) => [id, isEmpty(coordinates) ? name : `${name} (${[coordinates].flat().join(', ')})`])
	);
	const taken = new Set<string>();
	const files = all.trips.map((trip) => {
		const { title, start, text } = tripFile(db, trip, all, places);
		const base = `${typeof start === 'string' ? start : 'No date'} ${title}`.replace(/[\p{C}\\/:*?"<>|#^[\]]/gu, ' ').replace(/\s+/g, ' ').trim().slice(0, 80);
		let name = base;
		for (let n = 2; taken.has(name.toLowerCase()); n++) name = `${base} ${n}`;
		taken.add(name.toLowerCase());
		return { name: `${name}.md`, text };
	});
	return [{ name: 'trips.json', text: `${JSON.stringify(all, null, 2)}\n` }, ...files];
}

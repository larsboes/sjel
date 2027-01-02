/**
 * The plan of the Studio, for its page. Run on the Mac through push-snapshots, never on the node.
 *
 *   bun studio.ts <settings file>     print what the page gets
 *
 * The settings file is `~/.config/sjel/studio-folder`. Its first line is the folder with `docs/plan.md` and `docs/3d-experiments.md`.
 * Each further line replaces the name of a client: `Name = other words`.
 */
import { createHash } from 'node:crypto';
import { readFileSync, realpathSync } from 'node:fs';
import { basename, extname, join, resolve, sep } from 'node:path';
import { folderOf } from './journal.js';
import { SECTION_NAMES, SECTIONS, stepsOf, type Section } from './src/lib/studio/plan.js';

const TYPES: Record<string, string> = { '.webp': 'image/webp', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png' };
/** The app takes 4 MB for everything, and a picture grows by a third on the way. */
const MAX_PICTURES = 2.5 * 1024 * 1024;
const PICTURE = /^[ \t]*!\[([^\]]+)\]\(([^)\s]+)\)[ \t]*$/gm;

export function settingsOf(text: string) {
	const [first = '', ...lines] = text.split('\n').map((line) => line.trim()).filter((line) => line && !line.startsWith('#'));
	const names = lines.map((line) => {
		const at = line.indexOf('=');
		const [name, words] = [line.slice(0, at).trim(), line.slice(at + 1).trim()];
		if (at < 1 || !name || !words) throw new Error('A line of the settings is not "Name = other words".');
		return [name, words] as const;
	});
	// "Bakery North" must go before "Bakery".
	return { folder: folderOf(first), names: names.sort(([a], [b]) => b.length - a.length) };
}

/** Also inside a longer word, such as an address, so that no part of a name stays. */
export const withoutNames = (text: string, names: (readonly [string, string])[]) =>
	names.reduce((rest, [name, words]) => rest.replace(new RegExp(RegExp.escape(name), 'gi'), () => words), text);

/** The text below one heading, up to the next one of the same level. */
function sectionOf(markdown: string, title: string): string | null {
	const parts = markdown.split(/^## /m).slice(1);
	const found = parts.find((part) => part.startsWith(title));
	return found === undefined ? null : found.slice(found.indexOf('\n') + 1).trim();
}
/** The sentence behind a label, without its links. */
function lineOf(markdown: string, label: RegExp): string {
	const text = (label.exec(markdown)?.[1] ?? '').trim().replace(/\[([^\]]+)\]\([^)]+\)/g, '$1');
	return text.charAt(0).toUpperCase() + text.slice(1);
}

export function studioNotes(settings: string) {
	const { folder, names } = settingsOf(settings);
	const root = realpathSync(folder);
	const clean = (text: string) => withoutNames(text, names);
	const notes = Object.fromEntries(['plan', '3d-experiments'].map((name) => [name, readFileSync(join(root, 'docs', `${name}.md`), 'utf8').replaceAll('\r\n', '\n')]));
	const sections = Object.fromEntries(
		SECTION_NAMES.map((key) => {
			const [note, title] = SECTIONS[key];
			const text = sectionOf(notes[note]!, title);
			if (text === null) throw new Error(`docs/${note}.md has no heading "## ${title}…".`);
			return [key, clean(text.replace(PICTURE, '')).trim()];
		})
	) as Record<Section, string>;
	if (!stepsOf(sections.steps).length) throw new Error('docs/plan.md has no steps with a box.');
	let size = 0;
	const pictures = [...notes['3d-experiments']!.matchAll(PICTURE)].map(([, caption, path]) => {
		const file = realpathSync(resolve(root, 'docs', path!));
		const type = TYPES[extname(file).toLowerCase()];
		if (!file.startsWith(root + sep) || !type) throw new Error(`The picture ${basename(path!)} is not in the Studio folder, or not a WebP, JPEG or PNG.`);
		const bytes = readFileSync(file);
		size += bytes.byteLength;
		return { id: createHash('sha256').update(bytes).digest('hex').slice(0, 16), caption: clean(caption!), type, base64: bytes.toString('base64') };
	});
	if (size > MAX_PICTURES) throw new Error('The pictures are too large together.');
	return {
		schema_version: 1,
		generated: new Date().toISOString(),
		next: clean(lineOf(notes.plan!, /^\*\*Next action[^*]*\*\*(.+)$/m)),
		goal: clean(lineOf(notes['3d-experiments']!, /^\*\*Goal:\*\*(.+)$/m)),
		sections,
		pictures
	};
}

if (import.meta.main) {
	try {
		process.stdout.write(JSON.stringify(studioNotes(readFileSync(process.argv[2]!, 'utf8'))));
	} catch (error) {
		console.error((error as Error).message);
		process.exitCode = 1;
	}
}

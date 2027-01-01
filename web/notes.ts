/**
 * The notes of the open projects, for the Projects page. Run on the Mac through push-snapshots, never on the node.
 *
 *   bun notes.ts <settings file>             print the notes
 *   bun notes.ts <settings file> --headers   print the header of each project, also of the closed ones
 *   bun notes.ts <settings file> --set       change header fields as the standard input says, for web/move-projects
 *   bun notes.ts <settings file> --write     write steps and project text from the standard input into their notes
 *
 * Each line of the settings file is `<name> = <folder>`. The name starts the ID of every note in that folder.
 */
import { existsSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { deepEquals, YAML } from 'bun';
import { allowed } from './tasks.js';

const TYPES = ['project', 'workstream'];
const CLOSED = ['done', 'complete', 'archived', 'dropped'];
export const HEADER = /^---\r?\n([\s\S]*?)^---[ \t]*(?:\r?\n|$)([\s\S]*)$/m;
const words = (value: unknown) => (typeof value === 'string' ? value : '');

/** The folder of the Obsidian vault that holds this one, or an empty text. */
export function vaultFolder(folder: string): string {
	for (let at = folder; at !== dirname(at); at = dirname(at)) if (existsSync(join(at, '.obsidian'))) return at;
	return '';
}
/** The name of that vault, for links into it. */
const vaultOf = (folder: string) => basename(vaultFolder(folder));

/** Every note of a project, also of a closed one. */
function* projectFiles(folders: [name: string, folder: string][]) {
	for (const [name, folder] of folders) {
		const vault = vaultOf(folder);
		const pending = [''];
		while (pending.length) {
			const at = pending.pop()!;
			for (const entry of readdirSync(join(folder, at), { withFileTypes: true })) {
				if (!allowed(entry.name)) continue;
				const path = join(at, entry.name);
				if (entry.isDirectory()) pending.push(path);
				if (!entry.isFile() || !path.endsWith('.md')) continue;
				const parts = HEADER.exec(readFileSync(join(folder, path), 'utf8'));
				if (!parts || parts.index) continue;
				let fields: Record<string, unknown>;
				try {
					fields = (YAML.parse(parts[1]!) ?? {}) as Record<string, unknown>;
				} catch {
					throw new Error(`${name}/${path}: the header is not valid YAML.`);
				}
				if (!TYPES.includes(words(fields.type))) continue;
				const status = words(fields.status) || 'active';
				yield { id: `${name}/${path.slice(0, -3)}`.normalize('NFC'), file: join(folder, path), vault, status, closed: CLOSED.includes(status), fields, body: parts[2]! };
			}
		}
	}
}

/** For web/move-projects. The values are as the note has them. */
export const projectHeaders = (folders: [string, string][]) => ({
	schema_version: 1,
	projects: [...projectFiles(folders)].map(({ id, file, vault, closed, fields }) => ({ id, file, vault, closed, fields }))
});

export function projectNotes(folders: [string, string][]) {
	const notes = [...projectFiles(folders)].filter(({ closed }) => !closed).map(({ id, vault, status, fields, body }) => {
		const priority = Number(fields.priority);
		return { id, ...(words(fields.record) && { record: words(fields.record) }), vault, status, priority: [1, 2, 3].includes(priority) ? priority : null, next: words(fields.next), summary: words(fields.summary), body };
	});
	return { schema_version: 1, generated: new Date().toISOString(), notes };
}

type Step = { note: string; was: string; next: string };

/** The file of a note that `projectNotes` read. A link out of the folder leads to nothing. */
function fileOf(folders: [string, string][], id: string): string | null {
	const [name, ...path] = id.split('/');
	if (!path.length || path.some((part) => !part || part.startsWith('.') || !allowed(part))) return null;
	for (const [known, folder] of folders) {
		const file = join(folder, `${path.join('/')}.md`);
		if (known === name && existsSync(file) && realpathSync(file).startsWith(`${realpathSync(folder)}/`)) return realpathSync(file);
	}
	return null;
}

/** Changes only the line `next:` of one note, and only while it says what the owner saw. Returns a problem or an empty text. */
function writeStep(folders: [string, string][], { note, was, next }: Step): string {
	const file = fileOf(folders, note);
	if (!file) return 'The note is not there any more.';
	const old = readFileSync(file, 'utf8');
	const header = HEADER.exec(old);
	if (!header || header.index) return 'The note has no header.';
	const fields = (YAML.parse(header[1]!) ?? {}) as Record<string, unknown>;
	if (words(fields.record)) return 'This project is a record now. Change the step in the app.';
	// An earlier run wrote it and could not say so.
	if (words(fields.next) === next) return '';
	if (words(fields.next) !== was) return 'The note changed on the Mac.';
	const end = header[1]!.includes('\r\n') ? '\r\n' : '\n';
	const line = `next: ${JSON.stringify(next)}`;
	const changed = /^next:.*$/m.test(header[1]!) ? header[1]!.replace(/^next:[^\r\n]*/m, () => line) : `${header[1]}${line}${end}`;
	// A step over several lines, or a header that this cannot change without touching another field.
	let after: unknown;
	try {
		after = YAML.parse(changed);
	} catch {}
	if (!deepEquals(after, { ...fields, next })) return 'The header of the note has a form that only an editor can change.';
	const from = old.indexOf('\n') + 1;
	return replaceNote(file, old, old.slice(0, from) + changed + old.slice(from + header[1]!.length));
}

type HeaderEdit = { note: string; was: Record<string, unknown>; set: Record<string, string | number>; remove: string[] };
/** A word as it is, and any other text in quotes. */
const yaml = (value: string | number) => (typeof value === 'number' || (/^[\w-]+$/.test(value) && YAML.parse(value) === value) ? String(value) : JSON.stringify(value));

/** Sets and removes fields of one note, and only while its header is what the caller read. Returns a problem or an empty text. */
function writeHeader(folders: [string, string][], { note, was, set, remove }: HeaderEdit): string {
	const file = fileOf(folders, note);
	if (!file) return 'The note is not there any more.';
	const old = readFileSync(file, 'utf8');
	const header = HEADER.exec(old);
	if (!header || header.index) return 'The note has no header.';
	const fields = (YAML.parse(header[1]!) ?? {}) as Record<string, unknown>;
	const wanted = { ...Object.fromEntries(Object.entries(fields).filter(([key]) => !remove.includes(key))), ...set };
	// An earlier run wrote it.
	if (deepEquals(fields, wanted)) return '';
	if (!deepEquals(fields, was)) return 'The note changed on the Mac.';
	const end = header[1]!.includes('\r\n') ? '\r\n' : '\n';
	const kept: string[] = [];
	let at = -1;
	let skips = false;
	for (const line of header[1]!.split(/(?<=\n)/)) {
		const key = /^([\w-]+)[ \t]*:/.exec(line)?.[1];
		// Other lines belong to the field above them, such as the rest of a long text.
		if (key) skips = remove.includes(key) || key in set;
		else if (line.startsWith('#')) skips = false;
		if (!skips) kept.push(line);
		else if (at < 0) at = kept.length;
	}
	kept.splice(at < 0 ? kept.length : at, 0, ...Object.entries(set).map(([key, value]) => `${key}: ${yaml(value)}${end}`));
	const changed = kept.join('');
	let after: unknown;
	try {
		after = YAML.parse(changed);
	} catch {}
	if (!deepEquals(after, wanted)) return 'The header of the note has a form that only an editor can change.';
	const from = old.indexOf('\n') + 1;
	return replaceNote(file, old, old.slice(0, from) + changed + old.slice(from + header[1]!.length));
}

/** The notes that did not change, each with its reason. */
export const writeHeaders = (folders: [string, string][], edits: HeaderEdit[]) => ({
	problems: edits.flatMap((edit) => {
		let problem: string;
		try {
			problem = writeHeader(folders, edit);
		} catch {
			problem = 'The Mac could not write the note.';
		}
		return problem ? [{ note: edit.note, problem }] : [];
	})
});

export function replaceNote(file: string, old: string, updated: string): string {
	const copy = join(dirname(file), `.${crypto.randomUUID()}.sjel-new`);
	writeFileSync(copy, updated, { mode: statSync(file).mode, flag: 'wx' });
	try {
		if (readFileSync(file, 'utf8') !== old) return 'The note changed on the Mac.';
		renameSync(copy, file);
		return '';
	} finally {
		rmSync(copy, { force: true });
	}
}

export type Edit = { note: string; id: string; was: string; body: string };

/** Replaces the text below the header, and only while it says what the owner saw. Returns a problem or an empty text. */
export function replaceBody(file: string, old: string, was: string, body: string): string {
	if (!body.trim() || body.includes('\0') || body.length > 128_000) return 'The replacement text is empty or invalid.';
	const parts = HEADER.exec(old);
	const before = parts && !parts.index ? parts[2]! : old;
	const end = /^[^\n]*\r\n/.test(old) ? '\r\n' : '\n';
	const header = old.slice(0, old.length - before.length);
	const after = body.replace(/\r?\n/g, end);
	const updated = header + (!header || header.endsWith('\n') ? '' : end) + after + (before.endsWith('\n') && !after.endsWith('\n') ? end : '');
	// An earlier run wrote it.
	if (old === updated) return '';
	if (before !== was) return 'The note changed on the Mac.';
	return replaceNote(file, old, updated);
}

/** Check the file afresh. A project can move or close between snapshots. The header belongs to the Mac. */
function writeText(folders: [string, string][], { note, was, body }: Edit): string {
	const file = fileOf(folders, note);
	if (!file || vaultOf(dirname(file))) return 'The project is no longer in the configured folders.';
	const old = readFileSync(file, 'utf8');
	const parts = HEADER.exec(old);
	if (!parts || parts.index) return 'The note has no header.';
	const fields = (YAML.parse(parts[1]!) ?? {}) as Record<string, unknown>;
	if (!TYPES.includes(words(fields.type)) || CLOSED.includes(words(fields.status))) return 'This is no longer an open project.';
	return replaceBody(file, old, was, body);
}

export function writeTexts(folders: [string, string][], texts: Edit[]) {
	return texts.map((edit) => {
		let problem: string;
		try {
			problem = writeText(folders, edit);
		} catch {
			problem = 'The Mac could not write the note.';
		}
		return { note: edit.note, id: edit.id, ...(problem && { problem }) };
	});
}

export const writeSteps = (folders: [string, string][], steps: Step[]) => ({
	settled: steps.map((step) => {
		let problem: string;
		try {
			problem = writeStep(folders, step);
		} catch {
			problem = 'The Mac could not write the note.';
		}
		return { note: step.note, next: step.next, ...(problem && { problem }) };
	})
});

export function foldersOf(settings: string): [string, string][] {
	return settings.split('\n').filter((line) => line.trim()).map((line) => {
		const [, name, folder] = /^\s*([^=/]+?)\s*=\s*(.+?)\s*$/.exec(line) ?? [];
		if (!name || !folder) throw new Error('A line of the settings is not `<name> = <folder>`.');
		return [name, folder.replace(/^~(?=\/)/, homedir())];
	});
}

if (import.meta.main) {
	try {
		const folders = foldersOf(readFileSync(process.argv[2]!, 'utf8'));
		if (process.argv[3] === '--write') {
			const { steps, texts } = (await Bun.stdin.json()) as { steps: Step[]; texts?: Edit[] };
			process.stdout.write(JSON.stringify({ ...writeSteps(folders, steps), ...(texts && { texts: writeTexts(folders, texts) }) }));
		} else if (process.argv[3] === '--set') {
			process.stdout.write(JSON.stringify(writeHeaders(folders, (await Bun.stdin.json()) as HeaderEdit[])));
		} else process.stdout.write(JSON.stringify(process.argv[3] === '--headers' ? projectHeaders(folders) : projectNotes(folders)));
	} catch (error) {
		console.error((error as Error).message);
		process.exitCode = 1;
	}
}

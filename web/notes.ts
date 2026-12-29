/**
 * The notes of the open projects, for the Projects page. Run on the Mac through push-snapshots, never on the node.
 *
 *   bun notes.ts <settings file>             print the notes
 *   bun notes.ts <settings file> --write     write the next steps from the standard input into their notes
 *
 * Each line of the settings file is `<name> = <folder>`. The name starts the ID of every note in that folder.
 */
import { existsSync, readdirSync, readFileSync, realpathSync, renameSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { deepEquals, YAML } from 'bun';
import { allowed } from './tasks.js';

const TYPES = ['project', 'workstream'];
const CLOSED = ['done', 'complete', 'archived', 'dropped'];
const HEADER = /^---\r?\n([\s\S]*?)^---[ \t]*(?:\r?\n|$)([\s\S]*)$/m;
const words = (value: unknown) => (typeof value === 'string' ? value : '');

/** The Obsidian vault that holds the folder, for links into it, or an empty text. */
function vaultOf(folder: string): string {
	for (let at = folder; at !== dirname(at); at = dirname(at)) if (existsSync(join(at, '.obsidian'))) return basename(at);
	return '';
}

export function projectNotes(folders: [name: string, folder: string][]) {
	const notes = [];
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
				const status = words(fields.status) || 'active';
				if (!TYPES.includes(words(fields.type)) || CLOSED.includes(status)) continue;
				const priority = Number(fields.priority);
				notes.push({
					id: `${name}/${path.slice(0, -3)}`.normalize('NFC'),
					vault,
					status,
					priority: [1, 2, 3].includes(priority) ? priority : null,
					next: words(fields.next),
					summary: words(fields.summary),
					body: parts[2]!
				});
			}
		}
	}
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
	const copy = join(dirname(file), `.${basename(file)}.sjel-new`);
	writeFileSync(copy, old.slice(0, from) + changed + old.slice(from + header[1]!.length), { mode: statSync(file).mode });
	renameSync(copy, file);
	return '';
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
		const result = process.argv[3] === '--write' ? writeSteps(folders, ((await Bun.stdin.json()) as { steps: Step[] }).steps) : projectNotes(folders);
		process.stdout.write(JSON.stringify(result));
	} catch (error) {
		console.error((error as Error).message);
		process.exitCode = 1;
	}
}

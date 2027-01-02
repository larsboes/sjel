/**
 * The journal, for the Journal page. Run on the Mac through push-snapshots, never on the node.
 *
 *   bun journal.ts <settings file>             print every note of the journal
 *   bun journal.ts <settings file> --write     write the entries and texts from the standard input into the notes
 *
 *   bun journal.ts <settings file> --sync      import native captures and print the snapshot
 *
 * Line one names the journal folder. Optional line two names the former vault's Journal folder.
 */
import { existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join, relative } from 'node:path';
import { YAML } from 'bun';
import { importNative } from './journal-native.js';
import { HEADER, replaceBody, replaceNote, vaultFolder, type Edit } from './notes.js';
import { lineOf, monthOf, withEntry, type Entry } from './src/lib/journal/log.js';

const words = (value: unknown) => (typeof value === 'string' ? value : '');
const hidden = (name: string) => name.startsWith('.') || name === 'Credentials';

/** A header that is not valid YAML loses only its fields here. The text of the note still shows. */
function fieldsOf(header: string): Record<string, unknown> {
	try {
		return (YAML.parse(header) ?? {}) as Record<string, unknown>;
	} catch {
		return {};
	}
}

export function journalNotes(folder: string, linkVault = '') {
	// Without this, a folder that moved would empty the journal in the app.
	if (!lstatSync(folder).isDirectory()) throw new Error('The journal folder is not a folder.');
	const notes: { id: string; type: string; summary: string; status: string; body: string }[] = [];
	const pending = [''];
	while (pending.length) {
		const at = pending.pop()!;
		for (const entry of readdirSync(join(folder, at), { withFileTypes: true })) {
			if (hidden(entry.name)) continue;
			const path = join(at, entry.name);
			if (entry.isDirectory()) pending.push(path);
			if (!entry.isFile() || !path.endsWith('.md')) continue;
			const text = readFileSync(join(folder, path), 'utf8');
			const parts = HEADER.exec(text);
			const own = parts && !parts.index;
			const fields = own ? fieldsOf(parts[1]!) : {};
			notes.push({ id: path.slice(0, -3).normalize('NFC'), type: words(fields.type), summary: words(fields.summary), status: words(fields.status), body: own ? parts[2]! : text });
		}
	}
	if (!notes.length) throw new Error('The journal folder has no notes.');
	const vault = vaultFolder(folder);
	return {
		schema_version: 1,
		generated: new Date().toISOString(),
		vault: basename(vault),
		...(linkVault && { linkVault }),
		root: vault ? relative(vault, folder) : basename(folder),
		notes: notes.sort((a, b) => a.id.localeCompare(b.id, 'en'))
	};
}

/** The file of a note that `journalNotes` read. A link out of the folder leads to nothing. */
function fileOf(folder: string, id: string): string | null {
	const path = id.split('/');
	if (path.some((part) => !part || hidden(part))) return null;
	const file = join(folder, `${path.join('/')}.md`);
	return existsSync(file) && realpathSync(file).startsWith(`${realpathSync(folder)}/`) ? realpathSync(file) : null;
}

function writeText(folder: string, { note, was, body }: Edit): string {
	const file = fileOf(folder, note);
	return file ? replaceBody(file, readFileSync(file, 'utf8'), was, body) : 'The note is not there any more.';
}

const newMonth = (day: string) => {
	const title = new Date(`${day}T12:00:00Z`).toLocaleDateString('en-GB', { month: 'long', year: 'numeric', timeZone: 'UTC' });
	return `---\ntype: journal\nsummary: ""\ncategories:\n  - "[[Journal/Journal|Journal]]"\n---\n\n# ${title}\n\n## Log\n`;
};

/** Adds one entry to the log of its month. True when the note has it. */
function writeEntry(folder: string, entry: Entry): boolean {
	const id = monthOf(entry.day);
	const made = join(folder, `${id}.md`);
	if (!existsSync(made)) {
		mkdirSync(dirname(made), { recursive: true });
		writeFileSync(made, newMonth(entry.day), { flag: 'wx' });
	}
	const file = fileOf(folder, id);
	if (!file) return false;
	const old = readFileSync(file, 'utf8');
	const text = old.replaceAll('\r\n', '\n');
	// An earlier run wrote it and could not say so.
	if (`\n${text}\n`.includes(`\n${lineOf(entry)}\n`)) return true;
	const added = withEntry(text, entry);
	return !replaceNote(file, old, old.includes('\r\n') ? added.replaceAll('\n', '\r\n') : added);
}

/** A text that does not fit goes back to the owner. An entry that could not be written stays in the app for the next run. */
export function writeJournal(folder: string, { entries, texts }: { entries: Entry[]; texts: Edit[] }) {
	// The texts first: an entry changes the note that the owner saw.
	const settled = texts.map((edit) => {
		let problem: string;
		try {
			problem = writeText(folder, edit);
		} catch {
			problem = 'The Mac could not write the note.';
		}
		return { note: edit.note, id: edit.id, ...(problem && { problem }) };
	});
	const written = entries.filter((entry) => {
		try {
			return writeEntry(folder, entry);
		} catch {
			return false;
		}
	});
	return { texts: settled, entries: written.map(({ id }) => id) };
}

export const folderOf = (settings: string) => settings.trim().replace(/^~(?=\/)/, homedir());

if (import.meta.main) {
	try {
		const setting = process.argv[2]!;
		const [root, native, ...extra] = readFileSync(setting, 'utf8').trim().split(/\r?\n/).map(folderOf);
		if (!root || extra.length || !lstatSync(root).isDirectory()) throw new Error('Check the journal settings.');
		const folder = root;
		let linkVault = '';
		if (native) {
			const vault = vaultFolder(native);
			if (!vault || vault !== dirname(native) || basename(native) !== 'Journal' || vaultFolder(folder)) {
				throw new Error('The second line must name the old Journal folder in a separate vault.');
			}
			linkVault = basename(vault);
			if (process.argv[3] === '--sync' || process.argv[3] === '--write') {
				importNative(folder, native, setting + '.native.json');
			}
		}
		process.stdout.write(JSON.stringify(process.argv[3] === '--write' ? writeJournal(folder, await Bun.stdin.json()) : journalNotes(folder, linkVault)));
	} catch (error) {
		console.error((error as Error).message);
		process.exitCode = 1;
	}
}

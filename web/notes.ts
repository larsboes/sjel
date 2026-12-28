/**
 * The notes of the open projects, for the Projects page. Run on the Mac through push-snapshots, never on the node.
 *
 *   bun notes.ts <settings file>
 *
 * Each line of the settings file is `<name> = <folder>`. The name starts the ID of every note in that folder.
 */
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { YAML } from 'bun';
import { allowed } from './tasks.js';

const TYPES = ['project', 'workstream'];
const CLOSED = ['done', 'complete', 'archived', 'dropped'];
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
				const parts = /^---\r?\n([\s\S]*?)^---[ \t]*(?:\r?\n|$)([\s\S]*)$/m.exec(readFileSync(join(folder, path), 'utf8'));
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

export function foldersOf(settings: string): [string, string][] {
	return settings.split('\n').filter((line) => line.trim()).map((line) => {
		const [, name, folder] = /^\s*([^=/]+?)\s*=\s*(.+?)\s*$/.exec(line) ?? [];
		if (!name || !folder) throw new Error('A line of the settings is not `<name> = <folder>`.');
		return [name, folder.replace(/^~(?=\/)/, homedir())];
	});
}

if (import.meta.main) {
	try {
		process.stdout.write(JSON.stringify(projectNotes(foldersOf(readFileSync(process.argv[2]!, 'utf8')))));
	} catch (error) {
		console.error((error as Error).message);
		process.exitCode = 1;
	}
}

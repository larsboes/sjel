/** Project task headers only. Run on the Mac through push-snapshots, never on the node. */
import { closeSync, lstatSync, openSync, readSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { YAML } from 'bun';
import { projectOf } from './src/lib/server/overview/tasks.js';
import { isDate } from './src/lib/trips/time.js';

const skip = new Set(['Archive', 'Assets', 'Credentials', 'Documents', 'Sources']);
export const allowed = (name: string) => !name.startsWith('.') && !skip.has(name);

function header(file: string) {
	const handle = openSync(file, 'r');
	const bytes = Buffer.alloc(8192);
	let text: string;
	try {
		text = bytes.toString('utf8', 0, readSync(handle, bytes));
	} finally {
		closeSync(handle);
	}
	if (!text.startsWith('---\n') && !text.startsWith('---\r\n')) return {};
	const match = /^---\r?\n([\s\S]*?)^---\s*$/m.exec(text);
	if (!match) throw new Error('Unclosed task header.');
	return (YAML.parse(match[1]!) ?? {}) as Record<string, unknown>;
}

export function projectTasks(vault: string) {
	const root = join(vault, 'Projects');
	// The vault itself must answer. Its Projects folder is gone once all projects have moved out.
	if (!lstatSync(vault).isDirectory()) throw new Error('Expected a vault.');
	const tasks: { path: string; priority: number; doing: boolean; due: unknown }[] = [];
	if (!lstatSync(root, { throwIfNoEntry: false })?.isDirectory()) return { schema_version: 1, generated: new Date().toISOString(), tasks };
	for (const project of readdirSync(root, { withFileTypes: true })) {
		if (!project.isDirectory() || !allowed(project.name)) continue;
		const folder = join(root, project.name);
		/** The priority of each project folder. A task without its own inherits it. */
		const priorities = new Map<string, unknown>();
		const pending = [folder];
		while (pending.length) {
			const directory = pending.pop()!;
			for (const entry of readdirSync(directory, { withFileTypes: true })) {
				if (!allowed(entry.name)) continue;
				const path = join(directory, entry.name);
				if (entry.isDirectory()) pending.push(path);
				if (!entry.isFile() || !entry.name.endsWith('.md') || !directory.slice(folder.length).split('/').includes('Tasks')) continue;
				const fields = header(path);
				if (fields.type !== 'task' || (fields.status !== 'open' && fields.status !== 'doing')) continue;
				const name = path.slice(vault.length).replace(/^\/+/, '');
				const home = join(vault, name.slice(0, name.indexOf('/Tasks/')));
				if (!priorities.has(home)) {
					const owner = join(home, projectOf(name) + '.md');
					priorities.set(home, lstatSync(owner, { throwIfNoEntry: false })?.isFile() ? header(owner).priority ?? 3 : 3);
				}
				const rank = Number(fields.priority ?? priorities.get(home));
				tasks.push({
					path: name,
					priority: rank === 1 || rank === 2 ? rank : 3,
					doing: fields.status === 'doing',
					due: isDate(fields.due) ? fields.due : null
				});
			}
		}
	}
	return { schema_version: 1, generated: new Date().toISOString(), tasks };
}

if (import.meta.main) {
	try {
		process.stdout.write(JSON.stringify(projectTasks(process.argv[2]!)));
	} catch {
		console.error('Cannot read the project task headers. The previous snapshot stays in Sjel.');
		process.exitCode = 1;
	}
}

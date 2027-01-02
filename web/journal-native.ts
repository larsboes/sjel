/** Import captures that older native apps still write into the vault. Only the Mac runs this. */
import { linkSync, lstatSync, mkdirSync, readdirSync, readFileSync, realpathSync, unlinkSync, writeFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { replaceNote } from './notes.js';
import { withEntry } from './src/lib/journal/log.js';
import { isDate, isTime } from './src/lib/trips/time.js';
import { exactly, integer, nullable, object, record, text } from './src/lib/server/shape.js';

const stamp = object({ count: integer, hash: text });
const manifest = object({
	version: exactly(1),
	files: record(stamp),
	pending: nullable(object({ key: text, before: nullable(text), after: text, next: stamp }))
});
const hash = (value: string) => new Bun.CryptoHasher('sha256').update(value).digest('hex');
const stat = (path: string) => lstatSync(path, { throwIfNoEntry: false });
function requireSafe(ok: unknown): asserts ok {
	if (!ok) throw new Error('Journal conflict.');
}

function read(path: string) {
	const file = stat(path);
	if (!file) return null;
	requireSafe(file.isFile() && file.nlink === 1);
	const value = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(readFileSync(path));
	requireSafe(!value.includes('\0'));
	return value;
}

/** Replace the exact version we read. Publish a new file only if the name is still free. */
function save(path: string, old: string | null, value: string) {
	if (old !== null) {
		requireSafe(stat(path)?.isFile() && !replaceNote(path, old, value));
		return;
	}
	const temp = join(dirname(path), `.${crypto.randomUUID()}.sjel-new`);
	writeFileSync(temp, value, { flag: 'wx', mode: 0o600 });
	try {
		linkSync(temp, path);
	} finally {
		unlinkSync(temp);
	}
}

function logLines(month: string, note: string) {
	const sections = note.replaceAll('\r\n', '\n').split(/^## Log[ \t]*$/m);
	requireSafe(sections.length === 2);
	const lines = sections[1]!.split(/^#{1,2} /m, 1)[0]!.split('\n').filter((line) => line.trim());
	requireSafe(lines.length);
	return lines.map((line) => {
		const match = /^- (\d{4}-\d{2}-\d{2}) (\d\d:\d\d) (.+)$/.exec(line);
		requireSafe(match && isDate(match[1]) && match[1].startsWith(month) && isTime(match[2]) && match[3]!.trim());
		return { day: match[1], time: match[2], text: match[3]! };
	});
}

function checkMirror(name: string, note: string) {
	const body = note.replaceAll('\r\n', '\n');
	if (name === 'Weekly Digest.md') {
		const weeks = body.split(/^## Week ending /m).slice(1);
		for (const week of weeks) {
			const header = /^(\S+)\n+- \*\*Check-ins:\*\* \d+ /.exec(week);
			requireSafe(header && isDate(header[1]));
		}
		requireSafe(weeks.length);
	} else if (name.endsWith(' — Trip Journal.md')) {
		const markers = body.match(/<!-- smiverk:trip-photos:(?:start|end) -->/g);
		requireSafe(/^## Photos$/m.test(body) && markers?.length === 2 && markers[0]!.includes(':start') && markers[1]!.includes(':end'));
	} else {
		const month = name.slice(0, 7);
		const parts = body.split(/^## Check-ins$/m);
		requireSafe(parts.length === 2 && parts[0]!.includes(`# Mood Log ${month}`));
		const ids = new Set<string>();
		for (const line of parts[1]!.split('\n').filter((line) => line.trim())) {
			const match = /^- \*\*(\S+) (\S+)\*\* · `[^`]+`.* <!-- id:([\w-]+) -->$/.exec(line);
			requireSafe(match && isDate(match[1]) && match[1].startsWith(month) && isTime(match[2]) && !ids.has(match[3]!));
			ids.add(match[3]!);
		}
	}
}

function* captures(inbox: string) {
	for (const kind of ['Monthly', 'Mood', 'Reflections']) {
		const dir = join(inbox, kind);
		if (!stat(dir)) continue;
		requireSafe(stat(dir)?.isDirectory());
		for (const name of readdirSync(dir).sort()) {
			if (kind === 'Reflections') {
				if (name !== 'Weekly Digest.md' && !/^[^.].* — Trip Journal\.md$/.test(name)) continue;
			} else {
				if (!/^\d{4}-\d\d\.md$/.test(name)) continue;
				requireSafe(isDate(`${name.slice(0, 7)}-01`));
			}
			yield { kind, name, key: hash(join(kind, name).normalize('NFC')) };
		}
	}
}

/** The state holds hashes and counts only. Save the intended result before changing a note.
 * A retry can then distinguish a completed write from an identical second capture. */
export function importNative(folder: string, inbox: string, state: string): void {
	try {
		if (!stat(inbox)) return;
		requireSafe(stat(folder)?.isDirectory() && stat(inbox)?.isDirectory() && stat(dirname(state))?.isDirectory());
		const roots = [realpathSync(folder), realpathSync(inbox), join(realpathSync(dirname(state)), basename(state))];
		for (const root of roots) requireSafe(roots.filter((other) => root === other || root.startsWith(other + '/')).length === 1);
		let saved = read(state);
		const history = manifest(saved === null ? { version: 1, files: {}, pending: null } : JSON.parse(saved), '');
		const persist = () => {
			const value = JSON.stringify(history);
			save(state, saved, value);
			saved = value;
		};
		const sources = [...captures(inbox)];
		// Resolve a pending write first, before any other file can use its slot.
		if (history.pending) {
			const pending = history.pending;
			const file = sources.find((file) => file.key === pending.key);
			requireSafe(file && stat(join(folder, file.kind))?.isDirectory());
			const current = read(join(folder, file.kind, file.name));
			const digest = current === null ? null : hash(current);
			if (digest === pending.after) history.files[pending.key] = pending.next;
			else requireSafe(digest === pending.before);
			history.pending = null;
			persist();
		}
		for (const { kind, name, key } of sources) {
			const source = read(join(inbox, kind, name));
			requireSafe(source);
			const dir = join(folder, kind);
			if (!stat(dir)) mkdirSync(dir, { mode: 0o700 });
			requireSafe(stat(dir)?.isDirectory());
			const path = join(dir, name);
			const old = read(path);
			const previous = history.files[key];
			requireSafe(!previous || old !== null);
			let next = { count: 0, hash: hash(source) };
			let updated = source;
			if (kind === 'Monthly') {
				const lines = logLines(name.slice(0, 7), source);
				const count = previous?.count ?? 0;
				requireSafe(count >= 0 && count <= lines.length && (!previous || hash(JSON.stringify(lines.slice(0, count))) === previous.hash));
				if (count === lines.length) continue;
				next = { count: lines.length, hash: hash(JSON.stringify(lines)) };
				if (old !== null) {
					const merged = lines.slice(count).reduce(withEntry, old.replaceAll('\r\n', '\n'));
					updated = old.includes('\r\n') ? merged.replaceAll('\n', '\r\n') : merged;
				}
			} else {
				checkMirror(name, source);
				if (previous?.hash === next.hash) continue;
				requireSafe(old === null || old === source || hash(old) === previous?.hash);
			}
			if (old !== updated) {
				history.pending = { key, before: old === null ? null : hash(old), after: hash(updated), next };
				persist();
				save(path, old, updated);
				history.pending = null;
			}
			history.files[key] = next;
			persist();
		}
	} catch {
		throw new Error('Could not import native journal changes. Check both journals and the import state before retrying.');
	}
}

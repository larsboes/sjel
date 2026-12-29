/**
 * Splits the Markdown of a note into blocks that the page can show without HTML from the note. What it does not
 * know stays as the text that it is, so nothing of a note disappears.
 */
export type Span = { text: string; style?: 'strong' | 'link' | 'code'; href?: string };
/** Where a link inside the notes leads, or null. Without it, such a link stays as text. */
export type Resolve = (target: string) => string | null;
export type Block =
	| { type: 'heading'; level: number; spans: Span[] }
	| { type: 'text'; spans: Span[] }
	| { type: 'list'; items: Item[] }
	| { type: 'table'; head: Span[][]; rows: Span[][][] }
	| { type: 'code'; text: string };

/** `mark` is the number of the item, `done` the state of its checkbox, and `line` where that box is in the text. */
export type Item = { spans: Span[]; depth: number; mark?: string; done?: boolean; line?: number };

/** For a text of the app itself: a link to a note opens Obsidian, and one to a page of the app stays here. */
export const inApp: Resolve = (target) => (/^obsidian:\/\/|^\/(?![/\\])/.test(target) ? target : null);

const INLINE = /`([^`]+)`|\*\*(.+?)\*\*|(!?)\[\[([^\]]+)\]\]|\[([^\]]+)\]\(([^\s)]+)\)|(https?:\/\/[^\s<>|)]+)/g;

export function spansOf(text: string, resolve?: Resolve): Span[] {
	const spans: Span[] = [];
	let at = 0;
	for (const match of text.matchAll(INLINE)) {
		if (match.index > at) spans.push({ text: text.slice(at, match.index) });
		const [all, code, strong, embed, wiki, label, target, bare] = match;
		if (code) spans.push({ text: code, style: 'code' });
		else if (strong) spans.push(...spansOf(strong, resolve).map((s) => ({ style: 'strong' as const, ...s })));
		else if (wiki) {
			// `[[Folder/Note#Part|Alias]]`. In a table the bar is written as `\|`.
			const [note, alias] = wiki.split(/\\?\|/);
			const name = (alias ?? note!.split('/').at(-1)!.replace(/^#/, '')).trim();
			const href = embed ? null : resolve?.(note!);
			spans.push(href ? { text: name, style: 'link', href } : { text: embed ? `${name} (file in the vault)` : name, style: 'strong' });
		} else if (label && !/^https?:/.test(target!)) {
			const href = resolve?.(target!);
			spans.push(href ? { text: label, style: 'link', href } : { text: resolve ? label : all });
		} else spans.push({ text: label ?? bare ?? all, style: 'link', href: target ?? bare });
		at = match.index + all.length;
	}
	if (at < text.length) spans.push({ text: text.slice(at) });
	return spans;
}

/** The text with the checkbox in this line changed. */
export const tick = (markdown: string, line: number, done: boolean) =>
	markdown.split('\n').map((text, i) => (i === line ? text.replace(/\[[ xX]\]/, done ? '[x]' : '[ ]') : text)).join('\n');

const cells = (line: string, resolve?: Resolve) =>
	line
		.trim()
		.replace(/^\||\|$/g, '')
		.split(/(?<!\\)\|/)
		.map((cell) => spansOf(cell.trim(), resolve));

export function blocksOf(markdown: string, resolve?: Resolve): Block[] {
	const blocks: Block[] = [];
	const lines = markdown.split(/\r?\n/);
	for (let i = 0; i < lines.length; i++) {
		const line = lines[i]!;
		const last = blocks.at(-1);
		if (!line.trim()) continue;
		if (/^\s*(```|~~~)/.test(line)) {
			const end = lines.findIndex((l, n) => n > i && /^\s*(```|~~~)\s*$/.test(l));
			const stop = end < 0 ? lines.length : end;
			blocks.push({ type: 'code', text: lines.slice(i + 1, stop).join('\n') });
			i = stop;
			continue;
		}
		const heading = /^(#{1,6})\s+(.*)$/.exec(line);
		const item = /^(\s*)(?:[-*+]|(\d+)[.)])\s+(?:\[([ xX])\]\s+)?(.*)$/.exec(line);
		if (heading) blocks.push({ type: 'heading', level: heading[1]!.length, spans: spansOf(heading[2]!, resolve) });
		else if (item) {
			const [, indent, mark, box, text] = item;
			const entry: Item = { spans: spansOf(text!, resolve), depth: Math.min(2, Math.floor(indent!.replaceAll('\t', '  ').length / 2)) };
			if (mark) entry.mark = `${mark}.`;
			if (box) Object.assign(entry, { done: box !== ' ', line: i });
			if (last?.type === 'list' && lines[i - 1]!.trim()) last.items.push(entry);
			else blocks.push({ type: 'list', items: [entry] });
		} else if (line.trim().startsWith('|') && /^\s*\|[\s:|-]+\|?\s*$/.test(lines[i + 1] ?? '')) {
			const table = { type: 'table' as const, head: cells(line, resolve), rows: [] as Span[][][] };
			for (i += 2; lines[i]?.trim().startsWith('|'); i++) table.rows.push(cells(lines[i]!, resolve));
			i--;
			blocks.push(table);
		} else if (last?.type === 'list' && /^\s{2,}/.test(line) && lines[i - 1]!.trim()) {
			last.items.at(-1)!.spans.push({ text: ' ' }, ...spansOf(line.trim(), resolve));
		} else {
			const text = spansOf(line.replace(/^\s*>\s?(?:\[!\w+\][+-]?\s*)?/, ''), resolve);
			if (last?.type === 'text' && lines[i - 1]?.trim()) last.spans.push({ text: '\n' }, ...text);
			else blocks.push({ type: 'text', spans: text });
		}
	}
	return blocks;
}

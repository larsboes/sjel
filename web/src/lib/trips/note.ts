/**
 * Splits the Markdown of a note into blocks that the page can show without HTML from the note. What it does not
 * know stays as the text that it is, so nothing of a note disappears.
 */
export type Span = { text: string; style?: 'strong' | 'link'; href?: string };
export type Block =
	| { type: 'heading'; spans: Span[] }
	| { type: 'text'; spans: Span[] }
	| { type: 'list'; items: { spans: Span[]; depth: number }[] }
	| { type: 'table'; head: Span[][]; rows: Span[][][] }
	| { type: 'code'; text: string };

const INLINE = /\*\*(.+?)\*\*|(!?)\[\[([^\]]+)\]\]|\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s<>|)]+)/g;

export function spansOf(text: string): Span[] {
	const spans: Span[] = [];
	let at = 0;
	for (const match of text.matchAll(INLINE)) {
		if (match.index > at) spans.push({ text: text.slice(at, match.index) });
		const [all, strong, embed, wiki, label, href, bare] = match;
		if (strong) spans.push(...spansOf(strong).map((s) => ({ style: 'strong' as const, ...s })));
		else if (wiki) {
			// `[[Folder/Note#Part|Alias]]`. In a table the bar is written as `\|`.
			const [target, alias] = wiki.split(/\\?\|/);
			const name = (alias ?? target!.split('/').at(-1)!).trim();
			spans.push({ text: embed ? `${name} (file in the vault)` : name, style: 'strong' });
		} else spans.push({ text: label ?? bare ?? all, style: 'link', href: href ?? bare });
		at = match.index + all.length;
	}
	if (at < text.length) spans.push({ text: text.slice(at) });
	return spans;
}

const cells = (line: string) =>
	line
		.trim()
		.replace(/^\||\|$/g, '')
		.split(/(?<!\\)\|/)
		.map((cell) => spansOf(cell.trim()));

export function blocksOf(markdown: string): Block[] {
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
		const heading = /^#{1,6}\s+(.*)$/.exec(line);
		const item = /^(\s*)(?:[-*+]|\d+[.)])\s+(.*)$/.exec(line);
		if (heading) blocks.push({ type: 'heading', spans: spansOf(heading[1]!) });
		else if (item) {
			const entry = { spans: spansOf(item[2]!), depth: Math.min(2, Math.floor(item[1]!.replaceAll('\t', '  ').length / 2)) };
			if (last?.type === 'list' && lines[i - 1]!.trim()) last.items.push(entry);
			else blocks.push({ type: 'list', items: [entry] });
		} else if (line.trim().startsWith('|') && /^\s*\|[\s:|-]+\|?\s*$/.test(lines[i + 1] ?? '')) {
			const table = { type: 'table' as const, head: cells(line), rows: [] as Span[][][] };
			for (i += 2; lines[i]?.trim().startsWith('|'); i++) table.rows.push(cells(lines[i]!));
			i--;
			blocks.push(table);
		} else {
			const text = spansOf(line.replace(/^\s*>\s?/, ''));
			if (last?.type === 'text' && lines[i - 1]?.trim()) last.spans.push({ text: '\n' }, ...text);
			else blocks.push({ type: 'text', spans: text });
		}
	}
	return blocks;
}

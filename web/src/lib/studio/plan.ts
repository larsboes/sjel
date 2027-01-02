/** The plan of the Studio, from its Markdown. The Mac checks with it before it sends, and the page shows it. */
import { blocksOf, inApp, spansOf, type Block, type Item, type Span } from '../note/note.js';

/** `waits` is empty when the note names nothing. `holds` are the numbers of the open steps that wait for this one. */
export type Step = { number: number; text: Span[]; done: boolean; waits: Span[]; holds: number[] };

const WAITS = /\s*\bWaits for:\s*/;

const plainText = (spans: Span[]) => spans.map(({ text }) => text).join('');
/** A link inside the notes leads nowhere here, so only its words stay. */
const itemsOf = (markdown: string): Item[] => blocksOf(markdown, inApp).flatMap((block) => (block.type === 'list' ? block.items : []));

/** Cuts the text of an item at `Waits for:`, also when that stands behind a link. */
function parts(spans: Span[]): [Span[], Span[]] {
	const at = spans.findIndex(({ text, style }) => !style && WAITS.test(text));
	if (at < 0) return [spans, []];
	const [before = '', after = ''] = spans[at]!.text.split(WAITS);
	return [[...spans.slice(0, at), { text: before }], [{ text: after }, ...spans.slice(at + 1)].filter(({ text }) => text)];
}

/** `step 2` becomes a link to that step. */
const linked = (spans: Span[]): Span[] =>
	spans.flatMap((span) => (span.style ? [span] : spansOf(span.text.replace(/\bstep (\d+)\b/g, '[step $1](/studio#step-$1)'), inApp)));

export function stepsOf(markdown: string): Step[] {
	const steps = itemsOf(markdown)
		.filter(({ done }) => done !== undefined)
		.map(({ spans, done }, i) => {
			const [text, waits] = parts(spans);
			return { number: i + 1, text, done: done!, waits, holds: [] as number[] };
		});
	for (const step of steps) {
		if (step.done) continue;
		for (const [, number] of plainText(step.waits).matchAll(/\bstep (\d+)\b/g)) steps[Number(number) - 1]?.holds.push(step.number);
		step.waits = linked(step.waits);
	}
	return steps;
}

/** The sections of the notes that go to the app, by the start of their heading. Everything else stays on the Mac. */
export const SECTIONS = {
	steps: ['plan', 'Order of work'],
	questions: ['plan', 'Open decisions'],
	shape: ['plan', 'Proposed shape'],
	order: ['3d-experiments', 'Experiments'],
	result: ['3d-experiments', 'Result of'],
	tests: ['3d-experiments', 'Open tests'],
	counts: ['3d-experiments', 'A result counts']
} as const;
export type Section = keyof typeof SECTIONS;
export const SECTION_NAMES = Object.keys(SECTIONS) as Section[];

export const textOf = (markdown: string): Block[] => blocksOf(markdown, inApp);

import { expect, test } from 'bun:test';

/** Text must stay readable on every colour of every sky, on the page itself and on a card that lets the sky through. */
const css = await Bun.file(new URL('../../app.css', import.meta.url)).text();
type Colour = [number, number, number, number];

function parse(value: string): Colour {
	const hex = /^#([0-9a-f]{6})$/i.exec(value)?.[1];
	if (hex) return [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16)).concat(1) as Colour;
	const [r, g, b, a = 1] = value.match(/[\d.]+/g)!.map(Number);
	return [r!, g!, b!, a];
}
/** The light and the dark value of a variable in one block of the file. */
function pair(block: string, name: string): [Colour, Colour] {
	const found = new RegExp(`--${name}: light-dark\\((#\\w+|rgb\\([^)]*\\)), (#\\w+|rgb\\([^)]*\\))\\)`).exec(block);
	if (!found) throw new Error(`--${name} is missing`);
	return [parse(found[1]!), parse(found[2]!)];
}
const over = (top: Colour, below: Colour) => [0, 1, 2].map((i) => top[i]! * top[3] + below[i]! * (1 - top[3])).concat(1) as Colour;
function luminance([r, g, b]: Colour) {
	const [x, y, z] = [r, g, b].map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4));
	return 0.2126 * x! + 0.7152 * y! + 0.0722 * z!;
}
function contrast(a: Colour, b: Colour) {
	const [low, high] = [luminance(a), luminance(b)].sort((x, y) => x - y);
	return (high! + 0.05) / (low! + 0.05);
}

const root = css.slice(css.indexOf(':root {'), css.indexOf('}'));
const skies = [...css.matchAll(/^\.sky(?:\[data-time='(\w+)'\])? \{[^}]*--glow[^}]*\}/gm)];

test('text is readable on each sky', () => {
	expect(skies.map((sky) => sky[1] ?? 'day')).toEqual(['day', 'morning', 'evening', 'night']);
	const weak: string[] = [];
	for (const mode of [0, 1] as const) {
		const card = pair(root, 'card')[mode];
		for (const sky of skies) {
			for (const part of ['glow', 'far', 'low', 'bg']) {
				const back = pair(part === 'bg' ? root : sky[0], part)[mode];
				for (const text of ['text', 'muted', 'accent', 'warn', 'danger']) {
					for (const [place, ground] of [['page', back], ['card', over(card, back)]] as const) {
						const ratio = contrast(pair(root, text)[mode], ground);
						if (ratio < 4.5) weak.push(`${mode ? 'dark' : 'light'} ${sky[1] ?? 'day'} ${part}, ${text} on the ${place}: ${ratio.toFixed(2)}`);
					}
				}
			}
		}
	}
	expect(weak).toEqual([]);
});

test('the bar is readable above anything that scrolls behind it', () => {
	const weak: string[] = [];
	for (const mode of [0, 1] as const) {
		for (const behind of ['#000000', '#ffffff']) {
			const bar = over(pair(root, 'glass')[mode], parse(behind));
			const chosen = over(pair(root, 'glass-chosen')[mode], bar);
			for (const [text, ground] of [['muted', bar], ['text', bar], ['accent', chosen]] as const) {
				const ratio = contrast(pair(root, text)[mode], ground);
				if (ratio < 4.5) weak.push(`${mode ? 'dark' : 'light'}, ${text} above ${behind}: ${ratio.toFixed(2)}`);
			}
		}
	}
	expect(weak).toEqual([]);
});

test('text on a picture is readable on black and on white', () => {
	const panes = [...css.matchAll(/--on-picture: (rgb\([^)]*\))/g)].map((found) => parse(found[1]!));
	const [, saturate, darker] = /\.pane \{[^}]*\n\tbackdrop-filter: blur\([^)]*\) saturate\(([\d.]+)\) brightness\(([\d.]+)\)/.exec(css)!.map(Number);
	expect(saturate).toBeGreaterThan(1);
	// The first one needs the filter. The others work without it.
	expect(panes).toHaveLength(3);
	const weak: string[] = [];
	panes.forEach((pane, i) => {
		for (const light of [0, 255]) {
			const behind = Array(3).fill(i ? light : light * darker!).concat(1) as Colour;
			for (const text of ['text', 'muted', 'accent']) {
				const ratio = contrast(pair(root, text)[1], over(pane, behind));
				if (ratio < 4.5) weak.push(`pane ${i}, ${text} on ${light}: ${ratio.toFixed(2)}`);
			}
		}
	});
	expect(weak).toEqual([]);
});

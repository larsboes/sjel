/** What a scanned box looks like as furniture. The scan gives only a word and a size, so these are plain shapes and no copies. */
import * as THREE from 'three';
import { RoundedBoxGeometry } from 'three/examples/jsm/geometries/RoundedBoxGeometry.js';
import type { Size } from '../../plan.js';

const COLOURS = {
	wood: '#b98a5c',
	dark: '#5b4636',
	cloth: '#5f8a8b',
	cushion: '#7fa5a3',
	linen: '#f3efe7',
	blanket: '#7d9fa6',
	paint: '#f1eee8',
	white: '#fbfbf9',
	steel: '#b9c0c2',
	black: '#23282a',
	book: '#c4694a',
	leaf: '#d9b765',
	glass: '#a9cdd6'
};
type Paint = keyof typeof COLOURS;
const materials = new Map<string, THREE.MeshStandardMaterial>();
function paint(name: Paint, color: string): THREE.MeshStandardMaterial {
	const key = `${name} ${color}`;
	let found = materials.get(key);
	if (!found) {
		const metal = name === 'steel';
		found = new THREE.MeshStandardMaterial({ color, roughness: metal || name === 'black' ? 0.35 : 0.8, metalness: metal ? 0.6 : 0 });
		// `web/render-room` chooses wood, cloth or paint by this name.
		found.name = name;
		materials.set(key, found);
	}
	return found;
}

/** Builds inside a box that stands on zero. The front is at +z. */
class Builder {
	readonly group = new THREE.Group();
	constructor(
		private readonly main: Paint[],
		private readonly tint: string
	) {}
	private paint(name: Paint) {
		return paint(name, this.tint && this.main.includes(name) ? this.tint : COLOURS[name]);
	}
	/** `x` and `z` are the middle, and `y` is the lower edge. */
	box(name: Paint, w: number, h: number, d: number, x = 0, y = 0, z = 0, round = 0.015): void {
		const [a, b, c] = [w, h, d].map((n) => Math.max(0.004, n)) as [number, number, number];
		const radius = Math.min(round, Math.min(a, b, c) * 0.45);
		this.add(new THREE.Mesh(new RoundedBoxGeometry(a, b, c, 2, radius), this.paint(name)), x, y + b / 2, z);
	}
	disc(name: Paint, radius: number, h: number, x: number, y: number, z: number, deep = 1): void {
		const mesh = new THREE.Mesh(new THREE.CylinderGeometry(radius, radius, h, 32), this.paint(name));
		mesh.scale.z = deep;
		this.add(mesh, x, y + h / 2, z);
	}
	private add(mesh: THREE.Mesh, x: number, y: number, z: number): void {
		mesh.position.set(x, y, z);
		mesh.castShadow = mesh.receiveShadow = true;
		this.group.add(mesh);
	}
}
type Make = (b: Builder, w: number, h: number, d: number, hangs: boolean) => void;

const legs = (b: Builder, name: Paint, w: number, h: number, d: number, thick: number) => {
	for (const x of [-1, 1]) for (const z of [-1, 1]) b.box(name, thick, h, thick, x * (w / 2 - thick), 0, z * (d / 2 - thick), 0.008);
};
/** Doors or drawers on the front, each about half a metre wide. */
const fronts = (b: Builder, name: Paint, w: number, h: number, d: number, y: number) => {
	const count = Math.max(1, Math.round(w / 0.5));
	const each = w / count;
	for (let i = 0; i < count; i++) {
		const x = -w / 2 + each * (i + 0.5);
		b.box(name, each - 0.012, h - 0.012, 0.018, x, y + 0.006, d / 2 - 0.009, 0.004);
		b.box('steel', Math.min(0.14, each * 0.4), 0.012, 0.014, x, y + h - 0.07, d / 2 + 0.004, 0.004);
	}
};

const MAKE: Record<string, Make> = {
	bed(b, w, h, d) {
		const base = Math.min(0.28, h * 0.5);
		const mattress = Math.min(0.24, Math.max(0.1, h - base));
		b.box('wood', w, base, d, 0, 0, 0, 0.03);
		b.box('wood', w, Math.max(h, base + mattress + 0.2), 0.05, 0, 0, -d / 2 + 0.025, 0.02);
		b.box('linen', w - 0.06, mattress, d - 0.1, 0, base, 0.02, 0.07);
		b.box('blanket', w - 0.03, 0.07, d * 0.62, 0, base + mattress - 0.03, d * 0.17, 0.035);
		const pillows = w > 1.2 ? 2 : 1;
		for (let i = 0; i < pillows; i++)
			b.box('white', (w / pillows) * 0.8, 0.12, 0.38, (i - (pillows - 1) / 2) * (w / 2), base + mattress - 0.02, -d / 2 + 0.3, 0.06);
	},
	sofa(b, w, h, d) {
		const seat = Math.min(0.42, h * 0.55);
		const arm = Math.min(0.16, w * 0.14);
		b.box('cloth', w, seat - 0.12, d, 0, 0.05, 0, 0.05);
		b.box('cloth', w, h - 0.05, Math.min(0.22, d * 0.28), 0, 0.05, -d / 2 + Math.min(0.11, d * 0.14), 0.07);
		for (const side of [-1, 1]) b.box('cloth', arm, seat + 0.12, d, side * (w / 2 - arm / 2), 0.05, 0, 0.06);
		const room = w - 2 * arm;
		const count = Math.max(1, Math.round(room / 0.75));
		for (let i = 0; i < count; i++) b.box('cushion', room / count - 0.015, 0.15, d * 0.7, -room / 2 + (room / count) * (i + 0.5), seat - 0.09, d * 0.13, 0.05);
	},
	chair(b, w, h, d) {
		const seat = h > 0.6 ? Math.min(0.46, h * 0.55) : h;
		legs(b, 'dark', w * 0.86, seat - 0.03, d * 0.86, 0.035);
		b.box('wood', w * 0.92, 0.045, d * 0.9, 0, seat - 0.045, 0, 0.02);
		if (h <= 0.6) return;
		for (const side of [-1, 1]) b.box('dark', 0.035, h - seat, 0.035, side * w * 0.36, seat, -d * 0.41, 0.01);
		b.box('wood', w * 0.86, Math.min(0.22, (h - seat) * 0.6), 0.03, 0, h - Math.min(0.22, (h - seat) * 0.6), -d * 0.41, 0.014);
	},
	table(b, w, h, d) {
		b.box('wood', w, 0.04, d, 0, h - 0.04, 0, 0.012);
		legs(b, 'dark', w * 0.96, h - 0.04, d * 0.94, 0.05);
	},
	storage(b, w, h, d, hangs) {
		if (hangs || h < 1.1) {
			const foot = hangs ? 0 : 0.06;
			if (foot) b.box('dark', w * 0.94, foot, d * 0.9, 0, 0, -d * 0.03);
			b.box('paint', w, h - foot, d - 0.02, 0, foot, -0.01);
			fronts(b, 'white', w, h - foot, d, foot);
			return;
		}
		const board = 0.03;
		const columns = Math.max(1, Math.round(w / 0.45));
		const rows = Math.max(2, Math.round(h / 0.38));
		b.box('white', w, h, 0.015, 0, 0, -d / 2 + 0.008);
		for (let i = 0; i <= columns; i++) b.box('white', board, h, d, -w / 2 + board / 2 + (i * (w - board)) / columns, 0, 0, 0.005);
		for (let i = 0; i <= rows; i++) b.box('white', w, board, d, 0, (i * (h - board)) / rows, 0, 0.005);
		const [cell, tall] = [(w - board) / columns, (h - board) / rows];
		const things: Paint[] = ['cloth', 'book', 'leaf', 'dark', 'cushion'];
		for (let row = 0; row < rows; row++)
			for (let column = 0; column < columns; column++) {
				const n = row * 3 + column * 5;
				// Some shelves stay empty, so that it reads as a shelf and not as a wall.
				if (n % 4 === 3) continue;
				const share = 0.45 + (n % 3) * 0.17;
				b.box(things[n % things.length]!, (cell - board) * share, tall * (0.5 + (n % 2) * 0.2), d * 0.6, -w / 2 + cell * column + board + ((cell - board) * share) / 2, row * tall + board, 0, 0.01);
			}
	},
	refrigerator(b, w, h, d) {
		b.box('white', w, h, d - 0.04, 0, 0, -0.02, 0.025);
		const split = h > 1.2 ? h * 0.36 : 0;
		if (split) b.box('white', w - 0.01, split - 0.03, 0.035, 0, 0.02, d / 2 - 0.018);
		b.box('white', w - 0.01, h - split - 0.02, 0.035, 0, split + 0.005, d / 2 - 0.018);
		b.box('steel', 0.02, Math.min(0.4, h * 0.3), 0.03, -w / 2 + 0.06, split + 0.12, d / 2 + 0.01, 0.008);
	},
	oven(b, w, h, d) {
		b.box('white', w, h, d - 0.02, 0, 0, -0.01, 0.01);
		b.box('black', w * 0.86, h * 0.5, 0.02, 0, h * 0.16, d / 2 - 0.01, 0.01);
		b.box('steel', w * 0.7, 0.02, 0.03, 0, h * 0.72, d / 2 + 0.005, 0.008);
	},
	stove(b, w, h, d) {
		b.box('black', w, h, d, 0, 0, 0, 0.008);
		for (const x of [-1, 1]) for (const z of [-1, 1]) b.disc('steel', Math.min(w, d) * 0.15, 0.004, (x * w) / 4.4, h, (z * d) / 4.4);
	},
	sink(b, w, h, d) {
		b.box('white', w, h, d, 0, 0, 0, 0.04);
		b.box('steel', w * 0.74, 0.012, d * 0.6, 0, h - 0.008, d * 0.06, 0.005);
		b.box('steel', 0.025, 0.18, 0.025, 0, h, -d * 0.36, 0.01);
		b.box('steel', 0.025, 0.025, d * 0.3, 0, h + 0.17, -d * 0.22, 0.01);
	},
	toilet(b, w, h, d) {
		const seat = Math.min(0.42, h * 0.75);
		b.box('white', w * 0.94, Math.max(h, seat + 0.1), d * 0.24, 0, 0, -d * 0.38, 0.03);
		b.disc('white', w * 0.34, seat - 0.03, 0, 0, d * 0.06, (d * 0.36) / (w * 0.34));
		b.disc('paint', w * 0.45, 0.035, 0, seat - 0.03, d * 0.1, (d * 0.38) / (w * 0.45));
	},
	bathtub(b, w, h, d) {
		b.box('white', w, h, d, 0, 0, 0, 0.09);
		b.box('glass', w * 0.86, 0.01, d * 0.76, 0, h - 0.005, 0, 0.004);
	},
	washer(b, w, h, d) {
		b.box('white', w, h, d, 0, 0, 0, 0.02);
		b.box('black', w * 0.55, w * 0.55, 0.02, 0, h * 0.28, d / 2, 0.01);
		b.box('steel', w * 0.8, 0.05, 0.01, 0, h * 0.86, d / 2, 0.004);
	},
	screen(b, w, h, d) {
		b.box('black', w, h, Math.min(d, 0.06), 0, 0, 0, 0.01);
	}
};

/** What takes the colour of the thing. Its legs, handles and pillows keep theirs. */
const MAIN: Record<string, Paint[]> = {
	bed: ['wood'],
	sofa: ['cloth', 'cushion'],
	chair: ['wood'],
	table: ['wood'],
	storage: ['paint', 'white'],
	screen: ['black'],
	stove: ['black'],
	'': ['cushion']
};
const APPLIANCE: Paint[] = ['white'];

/** The words of RoomPlan, and common names of things that somebody tries out. */
const WORDS: [RegExp, keyof typeof MAKE][] = [
	[/\bbed\b|\bbett\b/, 'bed'],
	[/sofa|couch|armchair|sessel/, 'sofa'],
	[/chair|stool|stuhl|hocker/, 'chair'],
	[/table|desk|tisch/, 'table'],
	[/storage|shelf|shelves|cabinet|wardrobe|dresser|bookcase|regal|schrank|kommode/, 'storage'],
	[/fridge|refrigerator|freezer/, 'refrigerator'],
	[/oven|dishwasher/, 'oven'],
	[/stove|hob/, 'stove'],
	[/sink/, 'sink'],
	[/toilet/, 'toilet'],
	[/bathtub/, 'bathtub'],
	[/washer|dryer|washing machine/, 'washer'],
	[/television|monitor|\btv\b/, 'screen']
];
export const kindOf = (label: string): string => WORDS.find(([word]) => word.test(label.toLowerCase()))?.[1] ?? '';

const FLAT = 0.2;
/** The body of a piece, standing on zero. A thing that nobody knows stays a soft block. Without a tint it has the colours of its kind. */
export function bodyOf(label: string, { w, d, h }: Size, hangs: boolean, tint = ''): THREE.Group {
	const kind = kindOf(label);
	const make = h >= FLAT || kind === 'stove' ? MAKE[kind] : undefined;
	const builder = new Builder(MAIN[make ? kind : ''] ?? APPLIANCE, tint);
	// Something flat is a mat or a hob, and has no legs or doors.
	if (make) make(builder, w, h, d, hangs);
	else builder.box('cushion', w, h || 0.02, d, 0, 0, 0, 0.03);
	return builder.group;
}

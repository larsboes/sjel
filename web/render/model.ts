/**
 * Writes a room as a glTF file for Blender, and where to look and where its light comes from. `web/render-room` starts it:
 * bun render/model.ts <order.json> <folder>
 */
import * as THREE from 'three';
import { GLTFExporter } from 'three/examples/jsm/exporters/GLTFExporter.js';
import type { Arranged } from '../src/lib/server/rooms/store.js';
import { bodyOf, kindOf } from '../src/routes/rooms/[flat]/[stamp]/furniture.js';
import { frontOf, mainAngle, type Piece, type Point } from '../src/routes/rooms/plan.js';
import { changedIn, holesOf, hull, outward, type Hole, type Upright } from '../src/routes/rooms/space.js';
import { viewsOf, type View } from './views.js';

export type Order = {
	room: Arranged;
	/** Also the room as scanned, from the same places. */
	before: boolean;
	/** The names of the wanted views. None means all. */
	views: string[];
	/** The colour of a piece in the LiDAR points, by its ID. */
	measured: Record<string, string>;
	/** What the owner set: a part of a piece and its colour, and `floor`, `walls` and `door` under `room`. */
	colours: Record<string, Record<string, string>>;
};
type Triple = [number, number, number];
type Look = 'wood' | 'cloth' | 'metal' | 'gloss' | 'paint' | 'walls' | 'ceiling' | 'floor';

const THICK = 0.12;
const SHELL = { floor: '#8a7d70', walls: '#e4e0d8', ceiling: '#eeece7', frame: '#f0efec', door: '#eae8e2' };
const LOOKS: Record<string, Look> = { cloth: 'cloth', cushion: 'cloth', linen: 'cloth', blanket: 'cloth', steel: 'metal', black: 'gloss', glass: 'gloss', wood: 'wood', book: 'paint', leaf: 'paint' };
/** Only these have a grain. A brown stove stays plain. */
const GRAINED = ['bed', 'chair', 'table', 'storage'];
/** The bright colours of the web page would look like plastic in real light. */
const CALM: Record<string, string> = { wood: '#a98258', dark: '#3a2f28', cloth: '#8a8480', cushion: '#9a938e', linen: '#e9e4da', blanket: '#9a8a88', book: '#8d5240', leaf: '#a8905a', black: '#121314' };

/** Brown and not too pale or too dark, so that it gets a grain. */
export function isWood(colour: string): boolean {
	const { h, s, l } = new THREE.Color(colour).getHSL({ h: 0, s: 0, l: 0 }, THREE.SRGBColorSpace);
	return h > 0.03 && h < 0.13 && s > 0.2 && l > 0.15 && l < 0.75;
}

/** The name of a material starts with its look, and `scene.py` reads it there. */
function material(look: Look, id: string, color: string): THREE.MeshStandardMaterial {
	const made = new THREE.MeshStandardMaterial({ color, side: THREE.DoubleSide });
	made.name = `${look}|${id}`;
	return made;
}

function furnish(scene: THREE.Scene, { space, tints }: Arranged, pieces: Piece[], order: Order): void {
	const here = pieces.filter((p) => !p.away);
	for (const p of here) {
		const [kind, above] = [kindOf(p.label), space.low[p.id] ?? 0];
		const front = sideOf(p, order.room, pieces);
		const turn = Math.atan2(front.x, front.y);
		const across = Math.abs(front.x) > Math.abs(front.y);
		const own = order.colours[p.id] ?? {};
		const tint = tints[p.item] ?? '';
		// The points of a bed show its blanket and not its frame.
		const measured = p.added ? '' : (order.measured[p.id] ?? '');
		const size = { w: across ? p.d : p.w, d: across ? p.w : p.d, h: p.h || 0.02 };
		const plain = bodyOf(p.label, size, above > 0);
		const body = bodyOf(p.label, size, above > 0, tint || (kind === 'bed' ? '' : measured));
		const made = new Map<string, THREE.Material>();
		body.children.forEach((child, i) => {
			const mesh = child as THREE.Mesh<THREE.BufferGeometry, THREE.MeshStandardMaterial>;
			const part = mesh.material.name;
			const before = (plain.children[i] as typeof mesh).material;
			const isTinted = !before.color.equals(mesh.material.color);
			const colour = own[part] ?? (isTinted ? `#${mesh.material.color.getHexString()}` : part === 'blanket' && measured ? measured : (CALM[part] ?? `#${mesh.material.color.getHexString()}`));
			const soft = kind === 'bed' && part === 'white';
			const look = soft ? 'cloth' : LOOKS[part] === 'wood' || !LOOKS[part] ? (isWood(colour) && GRAINED.includes(kind) ? 'wood' : 'paint') : LOOKS[part]!;
			const key = `${look} ${colour}`;
			mesh.material = (made.get(key) ?? made.set(key, material(look, `${p.id} ${part}`, colour)).get(key)) as THREE.MeshStandardMaterial;
		});
		body.rotation.y = turn;
		const place = new THREE.Group().add(body);
		place.position.set(p.x, space.floor + above, p.y);
		place.rotation.y = (-p.turn * Math.PI) / 180;
		scene.add(place);
	}
}

const length = (s: Upright) => Math.hypot(s.x2 - s.x1, s.y2 - s.y1);
const outline = (h: Hole) => [[h.from, h.low], [h.to, h.low], [h.to, h.high], [h.from, h.high]].map(([x, y]) => new THREE.Vector2(x, y));

function build(scene: THREE.Scene, { space }: Arranged, own: Record<string, string>): void {
	const shell = { ...SHELL, ...own };
	const [walls, frame, door] = [material('walls', 'walls', shell.walls), material('paint', 'frame', shell.frame), material(isWood(shell.door) ? 'wood' : 'paint', 'door', shell.door)];
	for (const wall of space.walls) {
		const shape = new THREE.Shape(outline({ from: 0, to: length(wall), low: wall.low, high: wall.high }));
		for (const hole of holesOf(wall, [...space.doors, ...space.windows, ...space.openings])) shape.holes.push(new THREE.Path(outline(hole)));
		const out = outward(wall, space.walls);
		const outside = out !== null && out.x * (wall.y1 - wall.y2) + out.y * (wall.x2 - wall.x1) > 0;
		const back = out ? (outside ? 0 : -THICK) : -THICK / 2;
		const group = new THREE.Group();
		group.position.set(wall.x1, 0, wall.y1);
		group.rotation.y = -Math.atan2(wall.y2 - wall.y1, wall.x2 - wall.x1);
		const middle = back + THICK / 2;
		const box = (paint: THREE.Material, w: number, h: number, d: number, x: number, y: number, z = middle) => group.add(new THREE.Mesh(new THREE.BoxGeometry(w, h, d).translate(x, y, z), paint));
		group.add(new THREE.Mesh(new THREE.ExtrudeGeometry(shape, { depth: THICK, bevelEnabled: false }).translate(0, 0, back), walls));
		for (const hole of holesOf(wall, space.windows)) {
			const [w, h, x, y] = [hole.to - hole.from, hole.high - hole.low, (hole.from + hole.to) / 2, (hole.low + hole.high) / 2];
			for (const at of [hole.low + 0.03, hole.high - 0.03]) box(frame, w, 0.06, 0.07, x, at);
			for (const at of w > 1 ? [hole.from + 0.03, x, hole.to - 0.03] : [hole.from + 0.03, hole.to - 0.03]) box(frame, 0.06, h, 0.07, at, y);
			box(frame, w + 0.08, 0.025, 0.2, x, hole.low - 0.012, outside ? -0.06 : 0.06);
		}
		for (const hole of holesOf(wall, space.doors)) box(door, hole.to - hole.from, hole.high - hole.low, 0.05, (hole.from + hole.to) / 2, (hole.low + hole.high) / 2);
		scene.add(group);
	}
	const ground = (space.ground.length ? space.ground : [hull(space.walls)]).map((g) => new THREE.Shape(g.map((p) => new THREE.Vector2(p.x, p.y))));
	const top = Math.max(...space.walls.map((w) => w.high));
	for (const [look, y, colour] of [['floor', space.floor, shell.floor], ['ceiling', top, shell.ceiling]] as const) {
		const mesh = new THREE.Mesh(new THREE.ShapeGeometry(ground), material(look, look, colour));
		mesh.name = look;
		mesh.rotation.x = Math.PI / 2;
		mesh.position.y = y;
		scene.add(mesh);
	}
}

/** Blender has its height on z, and y runs away from the viewer. */
const turned = (p: Point, height: number): Triple => [p.x, -p.y, height];

/** The daylight comes in through each window. Without one, a lamp hangs below the ceiling. */
function lightsOf({ space }: Arranged) {
	return space.windows.flatMap((w) => {
		const wall = space.walls.find((o) => holesOf(o, [w]).length);
		const out = wall && outward(wall, space.walls);
		if (!out) return [];
		const middle = { x: (w.x1 + w.x2) / 2 - out.x * 0.2, y: (w.y1 + w.y2) / 2 - out.y * 0.2 };
		return [{ at: turned(middle, (w.low + w.high) / 2), way: turned({ x: -out.x, y: -out.y }, 0), width: length(w), height: w.high - w.low }];
	});
}

const sideOf = (piece: Piece, { space, plan }: Arranged, pieces: Piece[]): Point =>
	space.fronts[piece.id] ?? (piece.added ? { x: 0, y: 1 } : frontOf(plan.pieces.find((p) => p.id === piece.id) ?? piece, kindOf(piece.label), space.walls, pieces.filter((p) => kindOf(p.label) === 'table')));

const aim = (v: View, floor: number) => ({ name: v.name, eye: turned(v.eye, floor + v.eyeHeight), at: turned(v.at, floor + v.atHeight), lens: v.lens, open: v.open });

export async function plan(order: Order, folder: string) {
	const { room } = order;
	const changed = changedIn(room.pieces, room.plan.pieces);
	const angle = mainAngle(room.space.walls);
	const all = viewsOf(room.plan, room.space, room.pieces, room.pieces.filter((p) => changed.has(p.id)), (p) => sideOf(p, room, room.pieces), angle);
	const unknown = order.views.filter((name) => !all.some((v) => v.name === name));
	if (unknown.length) throw new Error(`This room has no view ${unknown.join(', ')}. It has ${all.map((v) => v.name).join(', ')}.`);
	const views = all.filter((v) => !order.views.length || order.views.includes(v.name));
	const files: { file: string; suffix: string }[] = [];
	const states = [{ name: 'room', pieces: room.pieces, suffix: '' }, ...(order.before ? [{ name: 'before', pieces: room.plan.pieces, suffix: '-before' }] : [])];
	for (const { name, pieces, suffix } of states) {
		const scene = new THREE.Scene();
		build(scene, room, order.colours.room ?? {});
		furnish(scene, room, pieces, order);
		const file = `${folder}/${name}.glb`;
		await Bun.write(file, (await new GLTFExporter().parseAsync(scene, { binary: true })) as ArrayBuffer);
		files.push({ file, suffix });
	}
	const ceiling = Math.max(...room.space.walls.map((w) => w.high));
	return { files, views: views.map((v) => aim(v, room.space.floor)), lights: lightsOf(room), lamp: turned(centre(room), ceiling - 0.3), angle };
}
function centre({ space }: Arranged): Point {
	const ends = hull(space.walls);
	return { x: ends.reduce((a, p) => a + p.x, 0) / ends.length, y: ends.reduce((a, p) => a + p.y, 0) / ends.length };
}

/** The exporter uses this class of browsers. Bun has only `Blob`. */
class Reader {
	result: ArrayBuffer | null = null;
	onloadend: (() => void) | null = null;
	readAsArrayBuffer(blob: Blob): void {
		void blob.arrayBuffer().then((bytes) => {
			this.result = bytes;
			this.onloadend?.();
		});
	}
}
Object.assign(globalThis, { FileReader: Reader });

if (import.meta.main) {
	const [order, folder] = process.argv.slice(2) as [string, string];
	try {
		await Bun.write(`${folder}/scene.json`, JSON.stringify(await plan((await Bun.file(order).json()) as Order, folder)));
	} catch (error) {
		console.error(error instanceof Error ? error.message : error);
		process.exit(1);
	}
}

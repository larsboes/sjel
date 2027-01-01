import * as THREE from 'three';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import type { SparkRenderer, SplatMesh } from '@sparkjsdev/spark';
import { frontOf, mainAngle, rotate, type Piece, type Point } from '../../plan.js';
import { holesOf, hull, outward, standing, type Photoreal, type Space, type Upright } from '../../space.js';
import { bodyOf, kindOf } from './furniture.js';

/** The model of the scan, the photoreal splat, or the splat with the outlines of the scan. */
export type Look = 'model' | 'photo' | 'both';
export type Colours = Record<'line' | 'accent' | 'danger' | 'text' | 'sign', string> & { dark: boolean };
type Handlers = {
	select: (id: string) => void;
	/** Without it, nothing can be dragged. */
	drag?: (id: string, to: Point) => void;
	drop?: () => void;
	/** Where somebody looks from now, for a second room that follows. */
	view?: (view: Viewpoint) => void;
};
export type Viewpoint = { inside: boolean; eye: Triple; target: Triple; yaw: number; pitch: number };
type Triple = [number, number, number];

const EYES = 1.6;
/** Metres in a second. */
const PACE = 1.8;
const TAP_PIXELS = 6;
/** From outside, the ceiling and the top of the walls would hide the room. */
const CUT_BELOW_CEILING = 0.35;
/** What the photos saw through a window or guessed behind a wall is left out from outside. */
const KEEP_AROUND_WALLS = 0.15;
const LETTER_PIXELS = 13;
const THICK = 0.09;
/** What stays of a wall that is folded away, so that the room keeps its edge. */
const STUB = 0.07;
const SLAB = 0.12;
/** The light of the room by day and by night. The things keep their colours. */
const LIGHT = {
	day: { room: 0.5, sun: 1.75, tint: '#fff4e2', wall: '#ebe8e1', glass: '#cfe8f2' },
	night: { room: 0.2, sun: 0.95, tint: '#ffd9a8', wall: '#b9bcb8', glass: '#2b4a63' }
};
const rad = THREE.MathUtils.degToRad;

export class RoomScene {
	private readonly renderer: THREE.WebGLRenderer;
	private readonly scene = new THREE.Scene();
	private readonly camera = new THREE.PerspectiveCamera(45, 1, 0.05, 200);
	private readonly orbit: OrbitControls;
	private readonly shell = new THREE.Group();
	private readonly outlines = new THREE.Group();
	private readonly furniture = new THREE.Group();
	private readonly walls: { mesh: THREE.Mesh; lines: THREE.Object3D; middle: THREE.Vector3; out: THREE.Vector3 | null }[] = [];
	private readonly box = new THREE.Box3();
	private readonly angle: number;
	private readonly stop = new AbortController();
	private spark?: SparkRenderer;
	private splat?: SplatMesh;
	private cut?: THREE.Object3D;
	private look: Look = 'model';
	private inside = false;
	private pieces: Piece[] = [];
	private readonly bodies = new Map<string, Body>();
	private readonly fronts = new Map<string, Point>();
	private readonly sun = new THREE.DirectionalLight(0xffffff, 1);
	private readonly wood = planks();
	private readonly room: THREE.Texture;
	private pointed = '';
	private ceiling?: THREE.Object3D;
	private changed = new Set<string>();
	private wrong = new Set<string>();
	private selected = '';
	private tints: Record<string, string> = {};
	/** The last viewpoint that the other room knows. */
	private told = '';
	private follows = false;
	private frame = 0;
	private last = 0;
	private framed = false;
	private readonly eye = new THREE.Vector3();
	private yaw = 0;
	private pitch = 0;
	private goal: THREE.Vector3 | null = null;
	private readonly held = new Set<string>();
	private pointer: { id: number; x: number; y: number; moved: boolean; piece: string; grip: Point; height: number } | null = null;

	constructor(
		private readonly canvas: HTMLCanvasElement,
		private readonly space: Space,
		private readonly start: Photoreal['start'],
		private colours: Colours,
		private readonly on: Handlers
	) {
		this.renderer = new THREE.WebGLRenderer({ canvas, alpha: true, antialias: true });
		this.renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
		this.angle = mainAngle(space.walls);
		for (const w of space.walls) {
			this.box.expandByPoint(new THREE.Vector3(w.x1, w.low, w.y1));
			this.box.expandByPoint(new THREE.Vector3(w.x2, w.high, w.y2));
		}
		const small = new THREE.PMREMGenerator(this.renderer);
		this.room = small.fromScene(new RoomEnvironment(), 0.04).texture;
		small.dispose();
		this.scene.environment = this.room;
		// The shadows are drawn again only after a change, so that turning the room stays cheap.
		this.renderer.shadowMap.enabled = true;
		this.renderer.shadowMap.type = THREE.PCFShadowMap;
		this.renderer.shadowMap.autoUpdate = false;
		this.wood.rotation = rad(this.angle);
		this.wood.anisotropy = Math.min(8, this.renderer.capabilities.getMaxAnisotropy());
		const size = this.box.getSize(new THREE.Vector3());
		const reach = Math.hypot(size.x, size.z) / 2 + 0.5;
		const middle = this.box.getCenter(new THREE.Vector3());
		this.sun.position.set(middle.x + reach * 0.5, this.box.max.y + reach, middle.z + reach * 0.35);
		this.sun.target.position.copy(middle);
		this.sun.castShadow = true;
		this.sun.shadow.mapSize.set(2048, 2048);
		this.sun.shadow.radius = 5;
		this.sun.shadow.bias = -0.0004;
		this.sun.shadow.normalBias = 0.02;
		Object.assign(this.sun.shadow.camera, { left: -reach, right: reach, top: reach, bottom: -reach, near: 0.1, far: reach * 4 });
		this.scene.add(this.sun, this.sun.target, this.shell, this.outlines, this.furniture);
		this.buildShell();

		this.orbit = new OrbitControls(this.camera, canvas);
		this.orbit.enableDamping = !matchMedia('(prefers-reduced-motion: reduce)').matches;
		this.orbit.maxPolarAngle = rad(88);
		this.orbit.minDistance = 0.8;
		this.orbit.maxDistance = 30;
		this.orbit.addEventListener('change', () => this.draw());
		this.reset();

		const { signal } = this.stop;
		// Before the orbit controls see it, so that a piece can be dragged without turning the room.
		canvas.addEventListener('pointerdown', (e) => this.down(e), { signal, capture: true });
		canvas.addEventListener('pointermove', (e) => this.move(e), { signal });
		canvas.addEventListener('pointerup', (e) => this.up(e, true), { signal });
		canvas.addEventListener('pointercancel', (e) => this.up(e, false), { signal });
		canvas.addEventListener('wheel', (e) => this.wheel(e), { signal, passive: false });
		canvas.addEventListener('keydown', (e) => this.key(e), { signal });
		canvas.addEventListener('keyup', (e) => this.held.delete(e.code), { signal });
		canvas.addEventListener('blur', () => this.held.clear(), { signal });
		const watch = new ResizeObserver(() => this.resize());
		watch.observe(canvas.parentElement!);
		signal.addEventListener('abort', () => watch.disconnect());
	}

	// --- What the page sets ---------------------------------------------------------------------------

	setFurniture(pieces: Piece[], changed: Set<string>, wrong: Set<string>, selected: string, tints: Record<string, string>): void {
		Object.assign(this, { pieces, changed, wrong, selected, tints });
		this.buildFurniture();
	}
	setColours(colours: Colours): void {
		this.colours = colours;
		this.buildShell();
		for (const id of this.bodies.keys()) this.drop(id);
		this.buildFurniture();
	}
	setLook(look: Look): void {
		const other = (look === 'model') !== (this.look === 'model');
		this.look = look;
		this.buildFurniture();
		// Inside, a good place for the photos can be too close to a wall of the model.
		if (this.inside && other) this.reset();
	}
	setInside(inside: boolean): void {
		if (inside === this.inside) return;
		this.inside = inside;
		this.orbit.enabled = !inside;
		this.held.clear();
		this.reset();
	}

	/** Looks from where somebody looks in another room, and does not tell it back. */
	setView(view: Viewpoint): void {
		if (view.inside !== this.inside) return;
		this.goal = null;
		if (view.inside) {
			this.eye.fromArray(view.eye);
			[this.yaw, this.pitch] = [view.yaw, view.pitch];
		} else {
			this.camera.position.fromArray(view.eye);
			this.orbit.target.fromArray(view.target);
		}
		this.follows = true;
		this.draw();
	}

	/** Loads the renderer for splats and the file only when somebody looks at it. */
	async loadSplat(url: string): Promise<void> {
		const [spark, answer] = await Promise.all([import('@sparkjsdev/spark'), fetch(url, { signal: this.stop.signal })]);
		if (!answer.ok) throw new Error(`The photoreal view answered ${answer.status}.`);
		const splat = new spark.SplatMesh({ fileBytes: await answer.arrayBuffer(), fileType: spark.SplatFileType.PCSOGSZIP });
		await splat.initialized;
		if (this.stop.signal.aborted) return splat.dispose();
		this.spark = new spark.SparkRenderer({ renderer: this.renderer, onDirty: () => this.draw() });
		this.splat = splat;
		const room = new spark.SplatEditSdf({ type: spark.SplatEditSdfType.BOX, opacity: 0, invert: true });
		const cut = new spark.SplatEdit({ rgbaBlendMode: spark.SplatEditRgbaBlendMode.MULTIPLY, sdfs: [room] });
		// The box stands along the walls, which are not along the axes of the scan.
		const ends = hull(this.space.walls).map((p) => rotate(p, -this.angle));
		const [xs, ys] = [ends.map((p) => p.x), ends.map((p) => p.y)];
		const [left, right, back, front] = [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)];
		const [low, high] = [this.space.floor - KEEP_AROUND_WALLS, this.box.max.y - CUT_BELOW_CEILING];
		const middle = rotate({ x: (left + right) / 2, y: (back + front) / 2 }, this.angle);
		room.position.set(middle.x, (low + high) / 2, middle.y);
		room.rotation.y = -rad(this.angle);
		room.scale.set((right - left) / 2 + KEEP_AROUND_WALLS, (high - low) / 2, (front - back) / 2 + KEEP_AROUND_WALLS);
		this.cut = cut;
		this.scene.add(this.spark, splat);
		this.apply();
	}

	/** One step on the screen as a step in the plan, along the walls. */
	nudgeOf(way: Point): Point {
		const right = new THREE.Vector3().setFromMatrixColumn(this.camera.matrixWorld, 0);
		const heading = THREE.MathUtils.radToDeg(Math.atan2(right.z, right.x));
		return rotate(way, this.angle + Math.round((heading - this.angle) / 90) * 90);
	}

	dispose(): void {
		this.stop.abort();
		cancelAnimationFrame(this.frame);
		this.orbit.dispose();
		for (const group of [this.shell, this.outlines, this.furniture]) clear(group);
		this.wood.dispose();
		this.room.dispose();
		this.splat?.dispose();
		this.spark?.dispose();
		this.renderer.dispose();
	}

	// --- Building -------------------------------------------------------------------------------------

	private buildShell(): void {
		clear(this.shell);
		clear(this.outlines);
		this.walls.length = 0;
		const { space, colours } = this;
		const light = colours.dark ? LIGHT.night : LIGHT.day;
		this.scene.environmentIntensity = light.room;
		this.sun.intensity = light.sun;
		this.sun.color.set(light.tint);

		const outline = space.ground.length ? space.ground : [hull(space.walls)];
		const slab = new THREE.ExtrudeGeometry(outline.map((g) => new THREE.Shape(g.map((p) => new THREE.Vector2(p.x, p.y)))), { depth: SLAB, bevelEnabled: false });
		const floor = new THREE.Mesh(slab, [new THREE.MeshStandardMaterial({ map: this.wood, roughness: 0.62 }), new THREE.MeshStandardMaterial({ color: light.wall })]);
		floor.rotation.x = Math.PI / 2;
		floor.position.y = space.floor;
		floor.receiveShadow = true;
		this.shell.add(floor);

		// Only somebody inside sees the ceiling.
		const top = new THREE.ShapeGeometry(outline.map((g) => new THREE.Shape(g.map((p) => new THREE.Vector2(p.x, p.y)))));
		this.ceiling = new THREE.Mesh(top, new THREE.MeshStandardMaterial({ color: light.wall, roughness: 1, side: THREE.DoubleSide, emissive: light.wall, emissiveIntensity: colours.dark ? 0.05 : 0.25 }));
		this.ceiling.rotation.x = Math.PI / 2;
		this.ceiling.position.y = this.box.max.y;
		this.shell.add(this.ceiling);

		const paint = () => new THREE.MeshStandardMaterial({ color: light.wall, roughness: 0.95 });
		const holes = [...space.doors, ...space.windows, ...space.openings];
		for (const wall of space.walls) {
			const shape = new THREE.Shape(corners(0, lengthOf(wall), wall.low, wall.high));
			for (const h of holesOf(wall, holes)) shape.holes.push(new THREE.Path(corners(h.from, h.to, h.low, h.high)));
			const out = outward(wall, space.walls);
			// The inside of the wall stays where it was measured.
			const outside = out && out.x * (wall.y1 - wall.y2) + out.y * (wall.x2 - wall.x1) > 0;
			const back = out ? (outside ? 0 : -THICK) : -THICK / 2;
			const solid = new THREE.ExtrudeGeometry(shape, { depth: THICK, bevelEnabled: false }).translate(0, 0, back);
			const mesh = new THREE.Mesh(solid, paint());
			mesh.receiveShadow = true;
			const flat = new THREE.ShapeGeometry(shape);
			const lines = edges(flat, colours.line);
			flat.dispose();
			const stub = new THREE.Group();
			for (const part of partsOf(wall, holesOf(wall, [...space.doors, ...space.openings]).filter((h) => h.low < wall.low + 0.2))) {
				const low = new THREE.Mesh(new THREE.BoxGeometry(part.to - part.from, STUB, THICK).translate((part.from + part.to) / 2, wall.low + STUB / 2, back + THICK / 2), paint());
				stub.add(low);
			}
			for (const part of [mesh, lines, stub]) stand(part, wall);
			this.shell.add(mesh, stub);
			this.outlines.add(lines);
			this.walls.push({
				mesh,
				lines,
				middle: new THREE.Vector3((wall.x1 + wall.x2) / 2, 0, (wall.y1 + wall.y2) / 2),
				out: out && new THREE.Vector3(out.x, 0, out.y)
			});
			// The frame and the glass fold away with their wall.
			for (const hole of holesOf(wall, space.windows)) {
				const [w, h] = [hole.to - hole.from, hole.high - hole.low];
				const white = new THREE.MeshStandardMaterial({ color: '#ffffff', roughness: 0.5 });
				const bar = (long: number, tall: number, x: number, y: number) =>
					mesh.add(new THREE.Mesh(new THREE.BoxGeometry(long, tall, THICK * 0.7).translate(hole.from + x, hole.low + y, back + THICK / 2), white));
				for (const y of [0.02, h - 0.02]) bar(w, 0.04, w / 2, y);
				for (const x of w > 1 ? [0.02, w / 2, w - 0.02] : [0.02, w - 0.02]) bar(0.04, h, x, h / 2);
				const glass = new THREE.Mesh(
					new THREE.PlaneGeometry(w, h).translate(hole.from + w / 2, hole.low + h / 2, back + THICK / 2),
					new THREE.MeshBasicMaterial({ color: light.glass, transparent: true, opacity: 0.55, side: THREE.DoubleSide, depthWrite: false })
				);
				mesh.add(glass);
			}
		}
		this.renderer.shadowMap.needsUpdate = true;
	}

	/** Which way a piece looks. It is settled by its first place, so that dragging does not turn it. */
	private frontOf(piece: Piece): number {
		let front = this.fronts.get(piece.id);
		if (!front) {
			front = this.space.fronts[piece.id] ?? (piece.added ? { x: 0, y: 1 } : frontOf(piece, kindOf(piece.label), this.space.walls, this.pieces.filter((p) => kindOf(p.label) === 'table')));
			this.fronts.set(piece.id, front);
		}
		return Math.atan2(front.x, front.y);
	}
	private drop(id: string): void {
		const body = this.bodies.get(id);
		if (!body) return;
		clear(body.hull);
		body.hull.removeFromParent();
		this.bodies.delete(id);
	}

	/** A body is built once. Dragging only moves it. */
	private buildFurniture(): void {
		const { colours } = this;
		const shown = this.look === 'photo' ? [] : this.pieces.filter((p) => !p.away);
		const ids = new Set(shown.map((p) => p.id));
		for (const id of [...this.bodies.keys()]) if (!ids.has(id)) this.drop(id);
		for (const p of shown) {
			const above = this.space.low[p.id] ?? 0;
			// A thing without a height is a flat mat on the floor.
			const height = p.h || 0.02;
			const tint = this.tints[p.item] ?? '';
			if (this.bodies.get(p.id)?.tint !== tint) this.drop(p.id);
			let body = this.bodies.get(p.id);
			if (!body) {
				const box = new THREE.BoxGeometry(p.w, height, p.d);
				const hull = new THREE.Mesh(box, new THREE.MeshBasicMaterial({ transparent: true, opacity: 0.2, depthWrite: false }));
				hull.name = p.id;
				const turn = this.frontOf(p);
				const across = Math.abs(Math.sin(turn)) > 0.5;
				const form = bodyOf(p.label, across ? { w: p.d, d: p.w, h: height } : { w: p.w, d: p.d, h: height }, above > 0, tint);
				form.rotation.y = turn;
				form.position.y = -height / 2;
				const frame = edges(box, colours.accent);
				const sign = this.sign(p.label, height);
				hull.add(form, frame, sign);
				this.furniture.add(hull);
				body = { hull, form, frame, sign, tint };
				this.bodies.set(p.id, body);
			}
			const { hull, form, frame, sign } = body;
			const [on, bad] = [p.id === this.selected, this.wrong.has(p.id)];
			hull.position.set(p.x, this.space.floor + above + height / 2, p.y);
			hull.rotation.y = -rad(p.turn);
			hull.material.color.set(bad ? colours.danger : colours.accent);
			frame.material.color.set(bad ? colours.danger : on || p.added ? colours.accent : colours.line);
			// In the photo, only what this layout changed needs a body. The rest is there already.
			form.visible = this.look === 'model' || this.changed.has(p.id);
			hull.material.visible = on || bad;
			frame.visible = on || bad || !form.visible;
			sign.visible = on || p.id === this.pointed;
		}
		this.renderer.shadowMap.needsUpdate = true;
		this.apply();
	}

	/** The name above a piece. It always faces the camera. */
	private sign(text: string, height: number): THREE.Sprite {
		const [pixels, pad] = [44, 26];
		const canvas = document.createElement('canvas');
		const pen = canvas.getContext('2d')!;
		const font = `600 ${pixels}px system-ui, sans-serif`;
		pen.font = font;
		const words = text.length > 24 ? `${text.slice(0, 23)}…` : text;
		canvas.width = Math.ceil(pen.measureText(words).width) + 2 * pad;
		canvas.height = pixels + pad;
		pen.font = font;
		pen.fillStyle = this.colours.sign;
		pen.roundRect(0, 0, canvas.width, canvas.height, canvas.height / 2);
		pen.fill();
		pen.fillStyle = this.colours.text;
		pen.textBaseline = 'middle';
		pen.fillText(words, pad, canvas.height / 2);
		const map = new THREE.CanvasTexture(canvas);
		map.colorSpace = THREE.SRGBColorSpace;
		const sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map, depthWrite: false, depthTest: false, sizeAttenuation: false }));
		sprite.center.set(0.5, 0);
		sprite.position.y = height / 2 + 0.06;
		sprite.renderOrder = 10;
		sprite.userData.shape = [canvas.width / pixels, canvas.height / pixels];
		sprite.raycast = () => {};
		return sprite;
	}

	private apply(): void {
		this.shell.visible = this.look === 'model';
		this.outlines.visible = this.look !== 'photo';
		if (this.ceiling) this.ceiling.visible = this.inside;
		if (this.splat) {
			this.splat.visible = this.look !== 'model';
			// Only from outside: inside, the ceiling belongs to the room.
			if (this.inside) this.cut?.removeFromParent();
			else if (this.cut) this.scene.add(this.cut);
		}
		this.draw();
	}

	// --- Camera ---------------------------------------------------------------------------------------

	reset(): void {
		const middle = this.box.getCenter(new THREE.Vector3());
		const size = this.box.getSize(new THREE.Vector3());
		this.goal = null;
		if (this.inside) {
			// The splat is sharp only near the places of its photos. Without one, the middle has to do.
			const spot = standing(this.space.walls, this.pieces.filter((p) => !p.away));
			const model = spot
				? { x: spot.x, z: spot.y, yaw: Math.atan2(-spot.way.x, -spot.way.y) }
				: { x: middle.x, z: middle.z, yaw: -rad(this.angle) };
			const { x, y, z, yaw, pitch } = (this.look !== 'model' && this.start) || { ...model, y: this.space.floor + EYES, pitch: -0.2 };
			this.eye.set(x, y, z);
			[this.yaw, this.pitch] = [yaw, pitch];
		} else {
			this.camera.fov = 45;
			this.camera.updateProjectionMatrix();
			const turn = -rad(this.angle) + rad(28);
			this.orbit.target.set(middle.x, this.space.floor + 0.5, middle.z);
			// A narrow picture needs more distance, until the whole room is in it.
			for (let far = Math.hypot(size.x, size.z) * 1.22, tries = 0; tries < 40; far *= 1.05, tries++) {
				this.camera.position.set(middle.x + Math.sin(turn) * far * 0.6, this.space.floor + far * 0.8, middle.z + Math.cos(turn) * far * 0.6);
				this.camera.lookAt(this.orbit.target);
				this.camera.updateMatrixWorld();
				if (this.framesRoom()) break;
			}
		}
		this.camera.fov = this.inside ? 70 : 45;
		this.camera.updateProjectionMatrix();
		this.orbit.update();
		this.apply();
	}

	/** The walls towards the camera are folded away, so only their lower edge counts. */
	private framesRoom(): boolean {
		return this.space.walls.every((w, i) => {
			const heights = this.hides(this.walls[i]!) ? [w.low] : [w.low, w.high];
			return [[w.x1, w.y1], [w.x2, w.y2]].every(([x, z]) =>
				heights.every((y) => {
					const at = new THREE.Vector3(x, y, z).project(this.camera);
					return Math.max(Math.abs(at.x), Math.abs(at.y)) < 0.96;
				})
			);
		});
	}
	/** From outside, a wall in front of the room would cover it. */
	private hides({ out, middle }: { out: THREE.Vector3 | null; middle: THREE.Vector3 }): boolean {
		return !this.inside && out !== null && out.dot(this.camera.position.clone().sub(middle)) > 0;
	}

	private resize(): void {
		const { clientWidth: w, clientHeight: h } = this.canvas.parentElement!;
		if (!w || !h) return;
		this.renderer.setSize(w, h, false);
		this.camera.aspect = w / h;
		this.camera.updateProjectionMatrix();
		// The distance from outside depends on the shape of the stage.
		if (!this.framed) this.reset();
		this.framed = true;
		this.draw();
	}

	private draw(): void {
		this.frame ||= requestAnimationFrame((now) => this.render(now));
	}

	private render(now: number): void {
		this.frame = 0;
		// The first picture after a pause must not jump.
		const seconds = Math.min(0.05, (now - this.last) / 1000);
		this.last = now;
		if (this.inside) this.walk(seconds);
		else this.orbit.update();
		for (const wall of this.walls) {
			const { mesh, lines } = wall;
			const hides = this.hides(wall);
			mesh.visible = !hides;
			lines.visible = !hides || this.look === 'both';
		}
		// The names keep their size on the screen, near and far.
		const letter = (LETTER_PIXELS * 2 * Math.tan(rad(this.camera.fov) / 2)) / this.canvas.clientHeight;
		this.furniture.traverse((part) => {
			if (!(part instanceof THREE.Sprite)) return;
			const [wide, tall] = part.userData.shape as [number, number];
			part.scale.set(wide * letter, tall * letter, 1);
		});
		this.renderer.render(this.scene, this.camera);
		if (this.on.view) this.tell(this.on.view);
	}
	private tell(view: NonNullable<Handlers['view']>): void {
		const [eye, target] = [this.camera.position, this.orbit.target].map((v) => v.toArray()) as [Triple, Triple];
		const now: Viewpoint = { inside: this.inside, eye, target, yaw: this.yaw, pitch: this.pitch };
		const key = JSON.stringify(now, (_, value) => (typeof value === 'number' ? value.toFixed(4) : value));
		if (key !== this.told && !this.follows) view(now);
		this.told = key;
		this.follows = false;
	}

	private walk(seconds: number): void {
		const has = (...codes: string[]) => Number(codes.some((c) => this.held.has(c)));
		const ahead = has('KeyW', 'ArrowUp') - has('KeyS', 'ArrowDown');
		const side = has('KeyD') - has('KeyA');
		const turn = has('ArrowLeft') - has('ArrowRight');
		if (ahead || side || turn) {
			this.goal = null;
			this.yaw += turn * 1.6 * seconds;
			this.step(ahead * PACE * seconds, side * PACE * seconds);
			this.draw();
		} else if (this.goal) {
			const way = this.goal.clone().sub(this.eye);
			const share = 1 - Math.exp(-6 * seconds);
			if (way.length() < 0.02) this.goal = null;
			else {
				this.eye.addScaledVector(way, share);
				this.draw();
			}
		}
		this.camera.position.copy(this.eye);
		this.camera.rotation.set(this.pitch, this.yaw, 0, 'YXZ');
	}
	private step(ahead: number, side: number): void {
		const [s, c] = [Math.sin(this.yaw), Math.cos(this.yaw)];
		this.eye.x = THREE.MathUtils.clamp(this.eye.x - s * ahead + c * side, this.box.min.x, this.box.max.x);
		this.eye.z = THREE.MathUtils.clamp(this.eye.z - c * ahead - s * side, this.box.min.z, this.box.max.z);
	}

	// --- Input ----------------------------------------------------------------------------------------

	private ray(event: PointerEvent): THREE.Raycaster {
		const { x, y, width, height } = this.canvas.getBoundingClientRect();
		const caster = new THREE.Raycaster();
		caster.setFromCamera(new THREE.Vector2(((event.clientX - x) / width) * 2 - 1, 1 - ((event.clientY - y) / height) * 2), this.camera);
		return caster;
	}
	private onLevel(event: PointerEvent, height: number): THREE.Vector3 | null {
		return this.ray(event).ray.intersectPlane(new THREE.Plane(new THREE.Vector3(0, 1, 0), -height), new THREE.Vector3());
	}
	private pieceAt(event: PointerEvent): THREE.Intersection | undefined {
		return this.ray(event).intersectObjects(this.furniture.children, false)[0];
	}

	/** The name of what is under the mouse. */
	private point(id: string): void {
		if (id === this.pointed) return;
		this.pointed = id;
		this.canvas.style.cursor = id ? 'pointer' : '';
		for (const [key, { sign }] of this.bodies) sign.visible = key === this.selected || key === id;
		this.draw();
	}
	private down(event: PointerEvent): void {
		if (event.button || this.pointer) return;
		const found = this.look === 'photo' ? undefined : this.pieceAt(event);
		const piece = this.pieces.find((p) => p.id === found?.object.name && p.id === this.selected);
		const at = found?.point;
		this.pointer = {
			id: event.pointerId,
			x: event.clientX,
			y: event.clientY,
			moved: false,
			// The first tap selects. So a finger on a large bed still turns the room.
			piece: piece && !this.inside && this.on.drag ? piece.id : '',
			grip: piece && at ? { x: piece.x - at.x, y: piece.y - at.z } : { x: 0, y: 0 },
			height: at?.y ?? 0
		};
		if (this.pointer.piece) this.orbit.enabled = false;
		if (this.pointer.piece || this.inside) this.canvas.setPointerCapture(event.pointerId);
	}
	private move(event: PointerEvent): void {
		const from = this.pointer;
		if (!from && event.pointerType === 'mouse') this.point(this.look === 'photo' ? '' : (this.pieceAt(event)?.object.name ?? ''));
		if (from?.id !== event.pointerId) return;
		const [dx, dy] = [event.clientX - from.x, event.clientY - from.y];
		if (!from.moved && Math.hypot(dx, dy) < TAP_PIXELS) return;
		from.moved = true;
		if (from.piece) {
			const at = this.onLevel(event, from.height);
			if (at) this.on.drag?.(from.piece, { x: at.x + from.grip.x, y: at.z + from.grip.y });
		} else if (this.inside) {
			// The room follows the finger.
			const turn = rad(this.camera.fov) / this.canvas.clientHeight;
			this.yaw += dx * turn;
			this.pitch = THREE.MathUtils.clamp(this.pitch + dy * turn, -1.3, 1.3);
			[from.x, from.y] = [event.clientX, event.clientY];
			this.draw();
		}
	}
	private up(event: PointerEvent, done: boolean): void {
		const from = this.pointer;
		if (from?.id !== event.pointerId) return;
		this.pointer = null;
		this.orbit.enabled = !this.inside;
		if (from.moved) {
			if (from.piece) this.on.drop?.();
			return;
		}
		if (!done) return;
		const found = this.look === 'photo' ? undefined : this.pieceAt(event);
		if (found || !this.inside) return this.on.select(found?.object.name ?? '');
		const to = this.onLevel(event, this.space.floor);
		if (!to || !this.box.clone().expandByScalar(0.3).containsPoint(to)) return;
		this.goal = to.setY(this.eye.y);
		if (!this.orbit.enableDamping) this.eye.copy(this.goal);
		this.draw();
	}
	private wheel(event: WheelEvent): void {
		if (!this.inside) return;
		event.preventDefault();
		this.goal = null;
		this.step(-event.deltaY * 0.004, 0);
		this.draw();
	}
	private key(event: KeyboardEvent): void {
		if (event.metaKey || event.ctrlKey || event.altKey) return;
		const arrow = event.code.startsWith('Arrow');
		if (!arrow && !['KeyW', 'KeyA', 'KeyS', 'KeyD'].includes(event.code)) return;
		event.preventDefault();
		if (this.inside) this.held.add(event.code);
		else if (arrow) {
			const about = this.camera.position.clone().sub(this.orbit.target);
			const at = new THREE.Spherical().setFromVector3(about);
			at.theta += { ArrowLeft: -0.12, ArrowRight: 0.12 }[event.code] ?? 0;
			at.phi = THREE.MathUtils.clamp(at.phi + ({ ArrowUp: -0.12, ArrowDown: 0.12 }[event.code] ?? 0), 0.05, this.orbit.maxPolarAngle);
			this.camera.position.setFromSpherical(at).add(this.orbit.target);
		}
		this.draw();
	}
}

type Body = {
	/** The box of the scan. It takes the clicks, and shows only a choice or a problem. */
	hull: THREE.Mesh<THREE.BoxGeometry, THREE.MeshBasicMaterial>;
	form: THREE.Group;
	frame: THREE.LineSegments<THREE.EdgesGeometry, THREE.LineBasicMaterial>;
	sign: THREE.Sprite;
	tint: string;
};

/** Boards of 20 cm, drawn once. The same numbers give the same floor each time. */
function planks(): THREE.CanvasTexture {
	const [side, rows, metres] = [1024, 10, 2];
	const canvas = document.createElement('canvas');
	canvas.width = canvas.height = side;
	const pen = canvas.getContext('2d')!;
	let seed = 7;
	const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
	const tall = side / rows;
	for (let row = 0; row < rows; row++) {
		const from = Math.floor(random() * side);
		// Two boards in each row. The second one runs over the edge, so the picture repeats without a seam.
		for (const [x, long] of [[from, side * 0.55], [from + side * 0.55, side * 0.45]] as const)
			for (const at of [x, x - side]) {
				const light = 63 + ((row * 37 + Math.round(long)) % 9);
				pen.fillStyle = `hsl(32 30% ${light}%)`;
				pen.fillRect(at, row * tall, long, tall);
				pen.fillStyle = 'rgb(70 45 25 / 0.35)';
				pen.fillRect(at, row * tall, 2, tall);
			}
		for (let i = 0; i < 26; i++) {
			pen.fillStyle = `rgb(90 60 35 / ${0.03 + random() * 0.07})`;
			pen.fillRect(random() * side, row * tall + random() * tall, 80 + random() * 300, 1 + random() * 1.5);
		}
		pen.fillStyle = 'rgb(70 45 25 / 0.35)';
		pen.fillRect(0, row * tall, side, 2);
	}
	const map = new THREE.CanvasTexture(canvas);
	map.colorSpace = THREE.SRGBColorSpace;
	map.wrapS = map.wrapT = THREE.RepeatWrapping;
	map.repeat.set(1 / metres, 1 / metres);
	return map;
}

/** The parts of a wall between its doors. */
function partsOf(wall: Upright, doors: { from: number; to: number }[]): { from: number; to: number }[] {
	const parts: { from: number; to: number }[] = [];
	let from = 0;
	for (const door of [...doors].sort((a, b) => a.from - b.from)) {
		if (door.from > from) parts.push({ from, to: door.from });
		from = Math.max(from, door.to);
	}
	if (lengthOf(wall) > from) parts.push({ from, to: lengthOf(wall) });
	return parts;
}

const lengthOf = (s: Upright) => Math.hypot(s.x2 - s.x1, s.y2 - s.y1);
const corners = (from: number, to: number, low: number, high: number) =>
	[[from, low], [to, low], [to, high], [from, high]].map(([x, y]) => new THREE.Vector2(x, y));

/** Puts a shape that starts at zero where the wall starts, and turns it along the wall. */
function stand(part: THREE.Object3D, at: Upright): void {
	part.position.set(at.x1, 0, at.y1);
	part.rotation.y = -Math.atan2(at.y2 - at.y1, at.x2 - at.x1);
}
function edges(geometry: THREE.BufferGeometry, color: string): THREE.LineSegments<THREE.EdgesGeometry, THREE.LineBasicMaterial> {
	const lines = new THREE.LineSegments(new THREE.EdgesGeometry(geometry), new THREE.LineBasicMaterial({ color }));
	lines.raycast = () => {};
	return lines;
}
/** The graphics card keeps what is not released. */
function clear(group: THREE.Object3D): void {
	group.traverse((part) => {
		if (!(part instanceof THREE.Mesh || part instanceof THREE.LineSegments || part instanceof THREE.Sprite)) return;
		part.geometry.dispose();
		for (const material of [part.material].flat()) {
			if (part instanceof THREE.Sprite) (material as THREE.SpriteMaterial).map?.dispose();
			material.dispose();
		}
	});
	group.clear();
}

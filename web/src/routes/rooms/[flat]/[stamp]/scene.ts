import * as THREE from 'three';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import type { SparkRenderer, SplatMesh } from '@sparkjsdev/spark';
import { mainAngle, rotate, type Piece, type Point } from '../../plan.js';
import { holesOf, hull, outward, type Photoreal, type Space, type Upright } from '../../space.js';

/** The model of the scan, the photoreal splat, or the splat with the outlines of the scan. */
export type Look = 'model' | 'photo' | 'both';
export type Colours = Record<'wall' | 'floor' | 'line' | 'piece' | 'accent' | 'danger' | 'text', string>;
type Handlers = {
	select: (id: string) => void;
	drag: (id: string, to: Point) => void;
	drop: () => void;
};

const EYES = 1.6;
/** Metres in a second. */
const PACE = 1.8;
const TAP_PIXELS = 6;
/** From outside, the ceiling and the top of the walls would hide the room. */
const CUT_BELOW_CEILING = 0.35;
/** What the photos saw through a window or guessed behind a wall is left out from outside. */
const KEEP_AROUND_WALLS = 0.15;
const LETTER_PIXELS = 13;
/** The outline of a face stays in front of the face. */
const BEHIND = { polygonOffset: true, polygonOffsetFactor: 1, polygonOffsetUnits: 1 };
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
	private changed = new Set<string>();
	private wrong = new Set<string>();
	private selected = '';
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
		const sun = new THREE.DirectionalLight(0xffffff, 1.4);
		sun.position.set(2, 5, 3);
		this.scene.add(new THREE.HemisphereLight(0xffffff, 0xb8c4c4, 2.2), sun, this.shell, this.outlines, this.furniture);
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
		const size = new ResizeObserver(() => this.resize());
		size.observe(canvas.parentElement!);
		signal.addEventListener('abort', () => size.disconnect());
	}

	// --- What the page sets ---------------------------------------------------------------------------

	setFurniture(pieces: Piece[], changed: Set<string>, wrong: Set<string>, selected: string): void {
		Object.assign(this, { pieces, changed, wrong, selected });
		this.buildFurniture();
	}
	setColours(colours: Colours): void {
		this.colours = colours;
		this.buildShell();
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
		const ground = new THREE.Shape(hull(space.walls).map((p) => new THREE.Vector2(p.x, p.y)));
		const floor = new THREE.Mesh(new THREE.ShapeGeometry(ground), new THREE.MeshLambertMaterial({ color: colours.floor, side: THREE.DoubleSide }));
		floor.rotation.x = Math.PI / 2;
		floor.position.y = space.floor - 0.01;
		this.shell.add(floor);

		const holes = [...space.doors, ...space.windows, ...space.openings];
		for (const wall of space.walls) {
			const shape = new THREE.Shape(corners(0, lengthOf(wall), wall.low, wall.high));
			for (const h of holesOf(wall, holes)) shape.holes.push(new THREE.Path(corners(h.from, h.to, h.low, h.high)));
			const geometry = new THREE.ShapeGeometry(shape);
			const mesh = new THREE.Mesh(geometry, new THREE.MeshLambertMaterial({ color: colours.wall, side: THREE.DoubleSide, ...BEHIND }));
			const lines = edges(geometry, colours.line);
			for (const part of [mesh, lines]) stand(part, wall);
			this.shell.add(mesh);
			this.outlines.add(lines);
			const out = outward(wall, space.walls);
			this.walls.push({
				mesh,
				lines,
				middle: new THREE.Vector3((wall.x1 + wall.x2) / 2, 0, (wall.y1 + wall.y2) / 2),
				out: out && new THREE.Vector3(out.x, 0, out.y)
			});
		}
		for (const pane of space.windows) {
			const glass = new THREE.Mesh(
				new THREE.ShapeGeometry(new THREE.Shape(corners(0, lengthOf(pane), pane.low, pane.high))),
				new THREE.MeshBasicMaterial({ color: colours.accent, transparent: true, opacity: 0.16, side: THREE.DoubleSide, depthWrite: false })
			);
			stand(glass, pane);
			this.shell.add(glass);
		}
	}

	private buildFurniture(): void {
		clear(this.furniture);
		const { colours } = this;
		if (this.look !== 'photo')
			for (const p of this.pieces.filter((p) => !p.away)) {
				const on = p.id === this.selected;
				// A thing without a height is a flat outline on the floor.
				const height = p.h || 0.02;
				const geometry = new THREE.BoxGeometry(p.w, height, p.d);
				const colour = this.wrong.has(p.id) ? colours.danger : on || p.added ? colours.accent : colours.piece;
				const material = new THREE.MeshLambertMaterial({ color: colour, ...BEHIND });
				// In the photo, only what this layout changed needs a body. The rest is there already.
				material.visible = this.look === 'model' || this.changed.has(p.id);
				const mesh = new THREE.Mesh(geometry, material);
				mesh.name = p.id;
				mesh.position.set(p.x, this.space.floor + (this.space.low[p.id] ?? 0) + height / 2, p.y);
				mesh.rotation.y = -rad(p.turn);
				mesh.add(edges(geometry, on ? colours.accent : colours.line));
				if (this.look === 'model' || on) mesh.add(this.sign(p.label, height));
				this.furniture.add(mesh);
			}
		this.apply();
	}

	/** The name above a piece. It always faces the camera. */
	private sign(text: string, height: number): THREE.Sprite {
		const [pixels, pad] = [44, 14];
		const canvas = document.createElement('canvas');
		const pen = canvas.getContext('2d')!;
		const font = `600 ${pixels}px system-ui, sans-serif`;
		pen.font = font;
		const words = text.length > 24 ? `${text.slice(0, 23)}…` : text;
		canvas.width = Math.ceil(pen.measureText(words).width) + 2 * pad;
		canvas.height = pixels + 2 * pad;
		pen.font = font;
		pen.fillStyle = this.colours.text;
		pen.textBaseline = 'middle';
		pen.fillText(words, pad, canvas.height / 2);
		const map = new THREE.CanvasTexture(canvas);
		map.colorSpace = THREE.SRGBColorSpace;
		const sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map, depthWrite: false, sizeAttenuation: false }));
		sprite.center.set(0.5, 0);
		sprite.position.y = height / 2 + 0.02;
		sprite.userData.shape = [canvas.width / pixels, canvas.height / pixels];
		sprite.raycast = () => {};
		return sprite;
	}

	private apply(): void {
		this.shell.visible = this.look === 'model';
		this.outlines.visible = this.look !== 'photo';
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
			const { x, y, z, yaw, pitch } = (this.look !== 'model' && this.start) || { x: middle.x, y: this.space.floor + EYES, z: middle.z, yaw: -rad(this.angle), pitch: -0.12 };
			this.eye.set(x, y, z);
			[this.yaw, this.pitch] = [yaw, pitch];
		} else {
			const far = Math.hypot(size.x, size.z) * 1.15 * Math.max(1, 1 / this.camera.aspect);
			const turn = -rad(this.angle) + rad(28);
			this.orbit.target.set(middle.x, this.space.floor + 0.5, middle.z);
			this.camera.position.set(middle.x + Math.sin(turn) * far * 0.6, this.space.floor + far * 0.8, middle.z + Math.cos(turn) * far * 0.6);
		}
		this.camera.fov = this.inside ? 70 : 45;
		this.camera.updateProjectionMatrix();
		this.orbit.update();
		this.apply();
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
		for (const { mesh, lines, middle, out } of this.walls) {
			const hides = !this.inside && out !== null && out.dot(this.camera.position.clone().sub(middle)) > 0;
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
			piece: piece && !this.inside ? piece.id : '',
			grip: piece && at ? { x: piece.x - at.x, y: piece.y - at.z } : { x: 0, y: 0 },
			height: at?.y ?? 0
		};
		if (this.pointer.piece) this.orbit.enabled = false;
		if (this.pointer.piece || this.inside) this.canvas.setPointerCapture(event.pointerId);
	}
	private move(event: PointerEvent): void {
		const from = this.pointer;
		if (from?.id !== event.pointerId) return;
		const [dx, dy] = [event.clientX - from.x, event.clientY - from.y];
		if (!from.moved && Math.hypot(dx, dy) < TAP_PIXELS) return;
		from.moved = true;
		if (from.piece) {
			const at = this.onLevel(event, from.height);
			if (at) this.on.drag(from.piece, { x: at.x + from.grip.x, y: at.z + from.grip.y });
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
			if (from.piece) this.on.drop();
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

const lengthOf = (s: Upright) => Math.hypot(s.x2 - s.x1, s.y2 - s.y1);
const corners = (from: number, to: number, low: number, high: number) =>
	[[from, low], [to, low], [to, high], [from, high]].map(([x, y]) => new THREE.Vector2(x, y));

/** Puts a shape that starts at zero where the wall starts, and turns it along the wall. */
function stand(part: THREE.Object3D, at: Upright): void {
	part.position.set(at.x1, 0, at.y1);
	part.rotation.y = -Math.atan2(at.y2 - at.y1, at.x2 - at.x1);
}
function edges(geometry: THREE.BufferGeometry, color: string): THREE.LineSegments {
	const lines = new THREE.LineSegments(new THREE.EdgesGeometry(geometry), new THREE.LineBasicMaterial({ color }));
	lines.raycast = () => {};
	return lines;
}
/** The graphics card keeps what is not released. */
function clear(group: THREE.Group): void {
	group.traverse((part) => {
		if (!(part instanceof THREE.Mesh || part instanceof THREE.LineSegments || part instanceof THREE.Sprite)) return;
		part.geometry.dispose();
		const material = part.material as THREE.Material & { map?: THREE.Texture | null };
		material.map?.dispose();
		material.dispose();
	});
	group.clear();
}

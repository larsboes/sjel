import {
	CustomBlending, DataTexture, FloatType, GLSL3, InstancedBufferAttribute, InstancedBufferGeometry, BufferAttribute, DynamicDrawUsage, Mesh, NearestFilter,
	OneFactor, OneMinusSrcAlphaFactor, PerspectiveCamera, RawShaderMaterial, RGBAFormat, Scene, Vector3, WebGLRenderer, type IUniform
} from 'three';
import { textWidth, type Direction } from '../../../routes/map/scene.js';
import { EDGE_FRAGMENT, EDGE_VERTEX, NODE_FRAGMENT, NODE_VERTEX } from './shaders.js';
import { AWAY, fit, Follow, hit, light, LIT, PLAIN, step, type Label, type Light, type Look, type Spot, type Web } from './view.js';

/** Colours as the browser resolves them, such as `rgb(4, 73, 79)`. */
export type Colours = Record<'accent' | 'warn' | 'danger' | 'text', string> & { areas: Map<string, string>; dark: boolean };
export type Inset = { left: number; bottom: number };
export type Glance = { node: number; x: number; y: number; r: number };
type Handlers = {
	select: (id: string) => void;
	/** The record under the mouse or the keyboard, at its place on the screen. */
	glance: (at: Glance | null) => void;
	/** The graphics card took the drawing away. */
	lost: () => void;
};

const FOV = 38;
const HALF = Math.tan((FOV / 2) * (Math.PI / 180));
/** Seconds: a flight to a record, the hand, the light and the first picture. */
const TIME = { flight: 0.62, hand: 0.09, light: 0.36, grow: 1.15 };
const TAP_PIXELS = 6;
const STEEP = 1.45;
const NEAREST = 26;
/** A record with one link keeps some of what is around it. */
const NEAR = 170;
/** Records in one row of the textures. */
const ROW = 64;
/** More records than anybody has. A sort key holds the distance and the place in the list. */
const ROOM = 65_536;
const LETTER = { name: 13, group: 14 };

const numbers = (colour: string): [number, number, number] => {
	const [r = 0, g = 0, b = 0] = (colour.match(/[\d.]+/g) ?? []).map(Number);
	return [r / 255, g / 255, b / 255];
};
const ease = (t: number) => 1 - (1 - t) ** 3;
const mix = (a: number, b: number, t: number) => a + (b - a) * t;

function table(rows: number): DataTexture {
	const texture = new DataTexture(new Float32Array(ROW * rows * 4), ROW, rows, RGBAFormat, FloatType);
	texture.minFilter = texture.magFilter = NearestFilter;
	texture.needsUpdate = true;
	return texture;
}
const valuesOf = (texture: DataTexture) => texture.image.data as unknown as Float32Array;

/** Draws the records as glass beads and their links as fine lines, in two calls. It draws only when something moves. */
export class SpaceScene {
	private readonly renderer: WebGLRenderer;
	private readonly scene = new Scene();
	private readonly camera = new PerspectiveCamera(FOV, 1, 1, 20_000);
	private readonly stop = new AbortController();
	private readonly still = matchMedia('(prefers-reduced-motion: reduce)');
	private readonly uniforms: Record<string, IUniform> = {
		uFrom: { value: null }, uTo: { value: null }, uLook: { value: null }, uState: { value: null },
		uGrow: { value: 1 }, uEase: { value: 1 }, uPixel: { value: 1 }, uSize: { value: [1, 1] }, uFog: { value: [0, 1] },
		uChosen: { value: -1 }, uCursor: { value: -1 }, uDark: { value: 0 }, uCalm: { value: 1 },
		uAccent: { value: [0, 0, 0] }, uWarn: { value: [0, 0, 0] }, uDanger: { value: [0, 0, 0] }
	};
	private readonly material = { node: this.shader(NODE_VERTEX, NODE_FRAGMENT), line: this.shader(EDGE_VERTEX, EDGE_FRAGMENT) };
	private beads?: Mesh<InstancedBufferGeometry>;
	private lines?: Mesh<InstancedBufferGeometry>;

	private web: Web = { nodes: [], index: new Map(), areas: [], pairs: new Uint32Array(0), loose: new Uint8Array(0), around: [] };
	private places = new Float32Array(0);
	private sizes = new Float32Array(0);
	private look: Look = { selected: '', path: [], hidden: new Set(), linkedOnly: false };
	private light: Light = light(this.web, this.look);
	private groups: { key: string; name: string; area: string; members: number[] }[] = [];
	private reach = 100;
	private farthest = 1000;

	/** Where the camera looks, from which side and from how far. The distance is a logarithm, so that zooming feels even. */
	private readonly eye = { x: new Follow(0), y: new Follow(0), z: new Follow(0), yaw: new Follow(0.5), pitch: new Follow(0.24), far: new Follow(6) };
	private pace = TIME.flight;
	private frame = 0;
	private last = 0;
	private seen = true;
	private framed = false;
	private grown = 1;
	private lit = 1;
	private width = 0;
	private middle = { x: 0, y: 0 };
	/** Pixels that something covers. The picture stands in the middle of the rest. */
	private inset: Inset = { left: 0, bottom: 0 };
	private height = 0;
	/** x, y, radius and distance of each record on the screen, for the last picture. */
	private screen = new Float32Array(0);
	/** New records have no place on the screen until the next picture. */
	private fresh = false;
	private keys = new Float64Array(0);
	private pointed = -1;
	private byKeyboard = false;
	private readonly fingers = new Map<number, { x: number; y: number }>();
	private travel = 0;
	private swing = { yaw: 0, pitch: 0, at: 0 };
	private zoomed = 0;
	private readonly pool = new Map<string, { element: HTMLElement; until: number }>();

	constructor(
		private readonly canvas: HTMLCanvasElement,
		private readonly names: HTMLElement,
		private colours: Colours,
		private readonly on: Handlers
	) {
		this.renderer = new WebGLRenderer({ canvas, alpha: true, antialias: false, depth: false, stencil: false, powerPreference: 'low-power' });
		this.renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
		this.renderer.setClearColor(0, 0);
		const { signal } = this.stop;
		canvas.addEventListener('pointerdown', (e) => this.down(e), { signal });
		canvas.addEventListener('pointermove', (e) => this.move(e), { signal });
		canvas.addEventListener('pointerup', (e) => this.up(e, true), { signal });
		canvas.addEventListener('pointercancel', (e) => this.up(e, false), { signal });
		canvas.addEventListener('pointerleave', () => !this.fingers.size && !this.byKeyboard && this.point(-1), { signal });
		canvas.addEventListener('contextmenu', (e) => e.preventDefault(), { signal });
		canvas.addEventListener('wheel', (e) => this.wheel(e), { signal, passive: false });
		canvas.addEventListener('blur', () => this.byKeyboard && this.point(-1), { signal });
		canvas.addEventListener('webglcontextlost', () => this.on.lost(), { signal });
		const size = new ResizeObserver(() => this.resize());
		size.observe(canvas.parentElement!);
		// Nothing moves for somebody who scrolled past it.
		const sight = new IntersectionObserver(([entry]) => {
			this.seen = entry!.isIntersecting;
			if (this.seen) this.draw();
		});
		sight.observe(canvas);
		signal.addEventListener('abort', () => (size.disconnect(), sight.disconnect()));
		this.paint();
		// The observer answers later, and a key can come first.
		this.resize();
	}

	private shader(vertexShader: string, fragmentShader: string): RawShaderMaterial {
		return new RawShaderMaterial({
			glslVersion: GLSL3, vertexShader, fragmentShader, uniforms: this.uniforms, transparent: true, depthTest: false, depthWrite: false,
			blending: CustomBlending, blendSrc: OneFactor, blendDst: OneMinusSrcAlphaFactor
		});
	}

	// --- What the page sets ---------------------------------------------------------------------------

	/** New records or new links. Records that were there before move to their new places. */
	setWeb(web: Web, places: Float32Array): void {
		const [before, old] = [this.web, this.places];
		const count = web.nodes.length;
		// The names of records that went away do not wait for their fade.
		for (const [key, { element }] of this.pool)
			if (!web.index.has(key)) {
				element.remove();
				this.pool.delete(key);
			}
		Object.assign(this, { web, places, screen: new Float32Array(count * 4), keys: new Float64Array(count), pointed: -1, fresh: true });
		this.on.glance(null);
		this.sizes = Float32Array.from(web.around, (around) => Math.min(9.5, 2.3 + 1.15 * Math.sqrt(around.length)));
		const far = Float32Array.from(web.nodes, (_, i) => Math.hypot(places[i * 3]!, places[i * 3 + 1]!, places[i * 3 + 2]!)).sort();
		this.reach = Math.max(30, far[Math.floor(far.length * 0.97)] ?? 0);

		const groups = new Map<string, (typeof this.groups)[number]>();
		web.nodes.forEach(({ group }, i) => {
			const area = web.areas[i]!;
			const key = `${area}\n${group ?? ''}`;
			if (!groups.has(key)) groups.set(key, { key: `@${key}`, name: group || area, area, members: [] });
			groups.get(key)!.members.push(i);
		});
		this.groups = [...groups.values()].filter((g) => g.members.length > 3).sort((a, b) => b.members.length - a.members.length || (a.key < b.key ? -1 : 1));

		const rows = Math.max(1, Math.ceil(count / ROW));
		for (const name of ['uFrom', 'uTo', 'uLook', 'uState']) {
			(this.uniforms[name]!.value as DataTexture | null)?.dispose();
			this.uniforms[name]!.value = table(rows);
		}
		const [from, to, state] = ['uFrom', 'uTo', 'uState'].map((name) => valuesOf(this.uniforms[name]!.value as DataTexture)) as [Float32Array, Float32Array, Float32Array];
		for (let i = 0; i < count; i++) {
			const known = before.index.get(web.nodes[i]!.id);
			for (let k = 0; k < 3; k++) {
				to[i * 4 + k] = places[i * 3 + k]!;
				from[i * 4 + k] = known === undefined ? places[i * 3 + k]! * 0.62 : old[known * 3 + k]!;
			}
			from[i * 4 + 3] = to[i * 4 + 3] = this.sizes[i]!;
			state.set([known === undefined ? 0 : 1, PLAIN, 1, PLAIN], i * 4);
		}
		// Thousands of lines share the ink of a few hundred.
		this.uniforms.uCalm!.value = Math.min(1, Math.max(0.3, Math.sqrt(500 / (web.loose.length + 1))));
		this.grown = this.still.matches ? 1 : 0;
		this.uniforms.uGrow!.value = this.grown;

		for (const mesh of [this.beads, this.lines]) {
			mesh?.geometry.dispose();
			mesh?.removeFromParent();
		}
		this.lines = this.mesh(this.material.line, { aEnds: [Float32Array.from(web.pairs), 2], aLine: [new Float32Array(web.loose.length * 3), 3] }, web.loose.length);
		this.beads = this.mesh(this.material.node, { aNode: [new Float32Array(count), 1] }, count);
		this.scene.add(this.lines, this.beads);
		this.paint();
		this.light = light(web, this.look);
		this.shine(true);
		this.frameAll(!before.nodes.length);
		if (this.light.focus.length) this.frameFocus();
	}
	private mesh(material: RawShaderMaterial, values: Record<string, [Float32Array, number]>, count: number): Mesh<InstancedBufferGeometry> {
		const geometry = new InstancedBufferGeometry();
		geometry.setAttribute('position', new BufferAttribute(new Float32Array([-1, -1, 0, 1, -1, 0, -1, 1, 0, 1, 1, 0]), 3));
		geometry.setIndex([0, 1, 2, 2, 1, 3]);
		for (const [name, [array, size]] of Object.entries(values)) geometry.setAttribute(name, new InstancedBufferAttribute(array, size).setUsage(DynamicDrawUsage));
		geometry.instanceCount = count;
		const mesh = new Mesh(geometry, material);
		mesh.frustumCulled = false;
		return mesh;
	}
	setColours(colours: Colours): void {
		this.colours = colours;
		this.paint();
		this.draw();
	}
	private paint(): void {
		const { uniforms, colours, web } = this;
		uniforms.uDark!.value = Number(colours.dark);
		uniforms.uAccent!.value = numbers(colours.accent);
		uniforms.uWarn!.value = numbers(colours.warn);
		uniforms.uDanger!.value = numbers(colours.danger);
		const look = uniforms.uLook!.value as DataTexture | null;
		if (!look) return;
		const plain = numbers(colours.accent);
		const areas = new Map([...colours.areas].map(([area, colour]) => [area, numbers(colour)]));
		// The last number is the ring: 1 for a finding, 2 for an urgent one.
		web.nodes.forEach((n, i) => valuesOf(look).set([...(areas.get(web.areas[i]!) ?? plain), n.urgent ? 2 : n.findings ? 1 : 0], i * 4));
		look.needsUpdate = true;
	}
	/** A new selection, path or filter. The camera goes to what leads now, or shows everything that is left. */
	setLook(look: Look): void {
		const before = this.look;
		this.look = look;
		this.light = light(this.web, look);
		if (this.pointed >= 0 && !this.light.shown[this.pointed]) this.point(-1);
		this.shine();
		if (!this.web.nodes.length) return;
		const moved = before.selected !== look.selected || before.path.join() !== look.path.join();
		const filtered = before.hidden !== look.hidden || before.linkedOnly !== look.linkedOnly;
		if (this.light.focus.length) {
			if (moved) this.frameFocus();
		} else if (moved || filtered) this.frameAll();
	}

	/** Sends the light of each record and line to the graphics card. It starts from what is on the screen now. */
	private shine(fresh = false): void {
		const { web, light, uniforms, pointed } = this;
		const texture = uniforms.uState!.value as DataTexture | null;
		if (!texture || !this.lines) return;
		const state = valuesOf(texture);
		const done = fresh ? 0 : ease(this.lit);
		const near = new Set(pointed < 0 ? [] : web.around[pointed]!.map((n) => n.line));
		for (let i = 0; i < web.nodes.length; i++) {
			const at = i * 4;
			state[at] = mix(state[at]!, state[at + 2]!, done);
			state[at + 1] = mix(state[at + 1]!, state[at + 3]!, done);
			state[at + 2] = light.shown[i]!;
			state[at + 3] = i === pointed ? LIT : light.nodes[i]!;
		}
		if (pointed >= 0) for (const { node } of web.around[pointed]!) state[node * 4 + 3] = Math.max(PLAIN, light.nodes[node]!);
		texture.needsUpdate = true;
		const lines = this.lines.geometry.getAttribute('aLine') as InstancedBufferAttribute;
		const values = lines.array as Float32Array;
		for (let i = 0; i < web.loose.length; i++) {
			values[i * 3] = web.loose[i]!;
			values[i * 3 + 1] = fresh ? PLAIN : mix(values[i * 3 + 1]!, values[i * 3 + 2]!, done);
			values[i * 3 + 2] = near.has(i) ? LIT : light.lines[i]!;
		}
		lines.needsUpdate = true;
		uniforms.uChosen!.value = web.index.get(this.look.selected) ?? -1;
		uniforms.uCursor!.value = this.byKeyboard ? pointed : -1;
		this.lit = this.still.matches ? 1 : 0;
		this.draw();
	}

	dispose(): void {
		this.stop.abort();
		cancelAnimationFrame(this.frame);
		for (const mesh of [this.beads, this.lines]) mesh?.geometry.dispose();
		for (const material of Object.values(this.material)) material.dispose();
		for (const name of ['uFrom', 'uTo', 'uLook', 'uState']) (this.uniforms[name]!.value as DataTexture | null)?.dispose();
		this.names.replaceChildren();
		this.renderer.dispose();
		// A browser keeps only a few of these, so this one goes now.
		this.renderer.forceContextLoss();
	}

	// --- Camera ---------------------------------------------------------------------------------------

	private go(to: Partial<Record<keyof SpaceScene['eye'], number>>, pace = TIME.flight): void {
		this.pace = pace;
		for (const [name, value] of Object.entries(to) as [keyof SpaceScene['eye'], number][]) {
			if (this.still.matches) this.eye[name].set(value);
			else this.eye[name].goal = value;
		}
		this.draw();
	}
	/** Looks at these records so that all of them fit, from the side where the camera is. */
	private frameOn(nodes: number[], least: number, jump = false, yaw = this.eye.yaw.goal): void {
		if (!nodes.length || !this.height) return;
		this.framed = true;
		const { places, sizes, width, height } = this;
		const pitch = this.eye.pitch.goal;
		const [right, up, back] = [[Math.cos(yaw), 0, -Math.sin(yaw)], [-Math.sin(yaw) * Math.sin(pitch), Math.cos(pitch), -Math.cos(yaw) * Math.sin(pitch)], [Math.sin(yaw) * Math.cos(pitch), Math.sin(pitch), Math.cos(yaw) * Math.cos(pitch)]] as [number[], number[], number[]];
		// The middle of what the camera would see. A few far records do not push the others together.
		const along = (axis: number[]) => {
			const values = nodes.map((i) => places[i * 3]! * axis[0]! + places[i * 3 + 1]! * axis[1]! + places[i * 3 + 2]! * axis[2]!).sort((a, b) => a - b);
			const cut = nodes.length > 60 ? Math.floor(nodes.length * 0.015) : 0;
			return [values[cut]!, values[values.length - 1 - cut]!] as const;
		};
		const [x, y, z] = [along(right), along(up), along(back)];
		const [middle, tall] = [[x, y, z].map(([low, high]) => (low + high) / 2) as [number, number, number], (HALF * (height - this.inset.bottom - 76)) / height];
		const wide = (HALF * (width - this.inset.left - 40)) / height;
		// Each record asks for its own distance. The nearest ones ask for the most.
		const wanted = nodes.map((i) => {
			const [px, py, pz] = [places[i * 3]!, places[i * 3 + 1]!, places[i * 3 + 2]!];
			const by = (axis: number[], k: number) => px * axis[0]! + py * axis[1]! + pz * axis[2]! - middle[k]!;
			const pad = sizes[i]! + 2;
			return by(back, 2) + Math.max((Math.abs(by(right, 0)) + pad) / wide, (Math.abs(by(up, 1)) + pad) / tall);
		}).sort((a, b) => a - b);
		const far = Math.max(least, wanted[wanted.length - 1 - (nodes.length > 60 ? Math.floor(nodes.length * 0.015) : 0)]!);
		const at = (k: number) => right[k]! * middle[0] + up[k]! * middle[1] + back[k]! * middle[2];
		const to = { x: at(0), y: at(1), z: at(2), yaw, far: Math.log(Math.max(NEAREST, far)) };
		if (jump) for (const [name, value] of Object.entries(to) as [keyof typeof to, number][]) this.eye[name].set(value);
		this.go(to);
	}
	private frameAll(jump = false): void {
		const nodes = [...this.light.shown.keys()].filter((i) => this.light.shown[i]);
		this.frameOn(nodes, 60, jump);
		this.farthest = Math.exp(this.eye.far.goal) * 1.7;
	}
	private frameFocus(): void {
		const { focus } = this.light;
		const { places } = this;
		if (this.look.path.length < 2) return this.frameOn(focus, NEAR);
		// A path runs from side to side.
		const [a, b] = [focus[0]!, focus.at(-1)!];
		const turn = Math.atan2(-(places[b * 3 + 2]! - places[a * 3 + 2]!), places[b * 3]! - places[a * 3]!);
		const nearest = turn + Math.round((this.eye.yaw.goal - turn) / Math.PI) * Math.PI;
		this.frameOn(focus, NEAR, false, nearest);
	}
	/** Everything, or what is selected. */
	reset(): void {
		if (this.light.focus.length) this.frameFocus();
		else this.frameAll();
	}
	/** Goes closer with a factor above 1. The point under the pointer stays there. */
	zoom(factor: number, x = this.middle.x, y = this.middle.y, pace = 0.3): boolean {
		const { eye } = this;
		const from = Math.exp(eye.far.goal);
		const to = Math.min(this.farthest, Math.max(NEAREST, from / factor));
		if (Math.abs(to - from) < 0.01) return false;
		this.pan((x - this.middle.x) * (1 - to / from), (y - this.middle.y) * (1 - to / from), from);
		this.go({ far: Math.log(to) }, pace);
		return true;
	}
	/** Moves the goal by pixels at a distance. */
	private pan(dx: number, dy: number, far = Math.exp(this.eye.far.goal)): void {
		const unit = (2 * HALF * far) / this.height;
		const [yaw, pitch] = [this.eye.yaw.goal, this.eye.pitch.goal];
		const [x, y] = [dx * unit, -dy * unit];
		this.go({
			x: this.eye.x.goal + Math.cos(yaw) * x - Math.sin(yaw) * Math.sin(pitch) * y,
			y: this.eye.y.goal + Math.cos(pitch) * y,
			z: this.eye.z.goal - Math.sin(yaw) * x - Math.cos(yaw) * Math.sin(pitch) * y
		}, this.pace);
	}
	private turn(yaw: number, pitch: number, pace: number): void {
		this.go({ yaw: this.eye.yaw.goal + yaw, pitch: Math.min(STEEP, Math.max(-STEEP, this.eye.pitch.goal + pitch)) }, pace);
	}
	setInset(inset: Inset): void {
		if (inset.left === this.inset.left && inset.bottom === this.inset.bottom) return;
		this.inset = inset;
		if (!this.width) return;
		this.lens();
		this.reset();
	}
	private lens(): void {
		const { camera, width, height, inset } = this;
		camera.aspect = width / height;
		camera.setViewOffset(width, height, -inset.left / 2, inset.bottom / 2, width, height);
		this.middle = { x: (width + inset.left) / 2, y: (height - inset.bottom) / 2 };
	}
	private resize(): void {
		const { clientWidth: w, clientHeight: h } = this.canvas.parentElement!;
		if (!w || !h || (w === this.width && h === this.height)) return;
		[this.width, this.height] = [w, h];
		this.renderer.setSize(w, h, false);
		this.lens();
		if (!this.framed && this.web.nodes.length) {
			this.frameAll(true);
			if (this.light.focus.length) this.frameFocus();
		} else this.reset();
	}

	// --- Drawing --------------------------------------------------------------------------------------

	private draw(): void {
		if (this.seen && !this.stop.signal.aborted) this.frame ||= requestAnimationFrame((now) => this.render(now));
	}
	private render(now: number): void {
		cancelAnimationFrame(this.frame);
		this.frame = 0;
		if (!this.width || !this.beads) return;
		// The first picture after a pause must not jump.
		const seconds = Math.min(0.034, Math.max(0.001, (now - this.last) / 1000));
		this.last = now;
		const { eye, uniforms, camera } = this;
		let moving = false;
		for (const [name, value] of Object.entries(eye)) {
			value.step(seconds, this.pace);
			if (!value.rests(name === 'yaw' || name === 'pitch' || name === 'far' ? 0.0004 : Math.exp(eye.far.now) * 0.0004)) moving = true;
		}
		if (this.grown < 1) this.grown = Math.min(1, this.grown + seconds / TIME.grow);
		if (this.lit < 1) this.lit = Math.min(1, this.lit + seconds / TIME.light);
		if (this.grown < 1 || this.lit < 1) moving = true;
		uniforms.uGrow!.value = ease(this.grown);
		uniforms.uEase!.value = ease(this.lit);

		const far = Math.exp(eye.far.now);
		camera.position.set(Math.sin(eye.yaw.now) * Math.cos(eye.pitch.now), Math.sin(eye.pitch.now), Math.cos(eye.yaw.now) * Math.cos(eye.pitch.now)).multiplyScalar(far);
		const target = new Vector3(eye.x.now, eye.y.now, eye.z.now);
		camera.position.add(target);
		camera.lookAt(target);
		camera.updateMatrixWorld();
		uniforms.uPixel!.value = (2 * HALF) / this.height;
		uniforms.uSize!.value = [this.width, this.height];
		uniforms.uFog!.value = [Math.max(1, far - this.reach * 0.15), far + this.reach * 1.25];
		this.project();
		this.renderer.render(this.scene, camera);
		// A name that fades out has to leave the page too.
		if (this.write(now)) moving = true;
		this.report();
		if (moving) this.draw();
	}

	/** The place of each record on the screen, and the order from the back to the front. */
	private project(): void {
		this.fresh = false;
		const { light, places, screen, keys, height, sizes } = this;
		const m = this.camera.matrixWorldInverse.elements;
		const from = valuesOf(this.uniforms.uFrom!.value as DataTexture);
		const grow = this.uniforms.uGrow!.value as number;
		const scale = height / (2 * HALF);
		const { middle } = this;
		const state = valuesOf(this.uniforms.uState!.value as DataTexture);
		let count = 0;
		for (let i = 0; i < light.shown.length; i++) {
			const [px, py, pz] = [mix(from[i * 4]!, places[i * 3]!, grow), mix(from[i * 4 + 1]!, places[i * 3 + 1]!, grow), mix(from[i * 4 + 2]!, places[i * 3 + 2]!, grow)];
			const x = m[0]! * px + m[4]! * py + m[8]! * pz + m[12]!;
			const y = m[1]! * px + m[5]! * py + m[9]! * pz + m[13]!;
			const far = -(m[2]! * px + m[6]! * py + m[10]! * pz + m[14]!);
			screen[i * 4] = middle.x + (x / far) * scale;
			screen[i * 4 + 1] = middle.y - (y / far) * scale;
			const r = (sizes[i]! / far) * scale;
			screen[i * 4 + 2] = r > 11 ? 11 + (r - 11) * 0.4 : r;
			screen[i * 4 + 3] = far;
			// A record that fades out still needs its drawing.
			if (far > 1 && (light.shown[i] || (state[i * 4]! > 0 && this.lit < 1))) keys[count++] = Math.round(-far * 64) * ROOM + i;
		}
		keys.subarray(0, count).sort();
		const order = this.beads!.geometry.getAttribute('aNode') as InstancedBufferAttribute;
		for (let k = 0; k < count; k++) (order.array as Float32Array)[k] = ((keys[k]! % ROOM) + ROOM) % ROOM;
		order.needsUpdate = true;
		this.beads!.geometry.instanceCount = count;
	}
	private spots(): (Spot | null)[] {
		// A key can come before the first picture.
		if (this.fresh) this.render(performance.now());
		return this.web.nodes.map((_, i) => {
			const [x, y, r, far] = this.screen.subarray(i * 4, i * 4 + 4) as unknown as [number, number, number, number];
			return far > 1 && x > -40 && y > -40 && x < this.width + 40 && y < this.height + 40 ? { x, y, r, far } : null;
		});
	}

	// --- Names ----------------------------------------------------------------------------------------

	/** Writes the names that matter most where they have room: the selection, then groups, then what most others link to.
	 *  Gives true while a name still fades out. */
	private write(now: number): boolean {
		const { web, light, screen, width, height, pool } = this;
		type Name = Label & { text: string; node: number; group: string; score: number };
		const wanted: Name[] = [];
		const chosen = web.index.get(this.look.selected) ?? -1;
		const add = (i: number, score: number) => {
			const [x, y, r, far] = [screen[i * 4]!, screen[i * 4 + 1]!, screen[i * 4 + 2]!, screen[i * 4 + 3]!];
			if (far < 1 || x < 0 || y < 0 || x > width || y > height) return;
			const text = web.nodes[i]!.label;
			wanted.push({ key: web.nodes[i]!.id, node: i, group: '', text, x, y: y + r + (i === chosen ? 9 : 4), w: Math.min(190, textWidth(text, LETTER.name) + 14), h: 21, score, leads: i === chosen });
		};
		if (light.focus.length) light.focus.forEach((i, rank) => add(i, i === chosen || this.look.path.length > 1 ? 1e6 : 1e3 / screen[i * 4 + 3]! + this.sizes[i]! - rank * 1e-6));
		else {
			const near = Math.exp(this.eye.far.now);
			for (const [rank, { key, name, members }] of this.groups.entries()) {
				const there = members.filter((i) => light.shown[i]);
				if (there.length < 4) continue;
				// It stands above its group, like a title.
				let [x, y, far] = [0, Infinity, 0];
				for (const i of there) {
					x += screen[i * 4]! / there.length;
					y = Math.min(y, screen[i * 4 + 1]! - screen[i * 4 + 2]!);
					far += screen[i * 4 + 3]! / there.length;
				}
				// Close to a group, its records have their own names.
				if (far > this.reach * 0.9) wanted.push({ key, node: -1, group: this.groups[rank]!.area, text: name, x, y: Math.max(6, y - 30), w: textWidth(name, LETTER.group) + 18, h: 24, score: 1e5 - rank });
			}
			for (let i = 0; i < light.shown.length; i++) if (light.shown[i] && screen[i * 4 + 3]! < near * 1.35) add(i, (this.sizes[i]! / screen[i * 4 + 3]!) * near * (pool.has(web.nodes[i]!.id) ? 1.3 : 1));
		}
		// What leads has a name also at the edge.
		const [left, right] = [this.inset.left + 5, width - 5];
		for (const w of wanted) if (w.score >= 1e5 || light.focus.length) w.x = Math.min(right - w.w / 2, Math.max(left + w.w / 2, w.x));
		wanted.sort((a, b) => b.score - a.score);
		const most = Math.min(26, Math.max(6, Math.round((width * height) / 26_000)));
		const kept = new Set<string>();
		if (this.grown > 0.55)
			for (const label of fit(wanted.slice(0, 160), light.focus.length ? most + 6 : most, { left: this.inset.left, right: width, bottom: height - this.inset.bottom - 6 }, this.large(chosen))) {
				kept.add(label.key);
				let item = pool.get(label.key);
				if (!item) {
					const element = document.createElement('span');
					// A name can come from a package of other people, so it is only text.
					element.textContent = label.text;
					if (label.node >= 0) element.dataset.id = label.key;
					else {
						element.dataset.group = '';
						element.dataset.area = label.group;
					}
					this.names.append(element);
					pool.set(label.key, (item = { element, until: 0 }));
					// The browser has to see it once before it can fade in.
					void element.offsetWidth;
				}
				item.until = 0;
				item.element.toggleAttribute('data-on', true);
				item.element.toggleAttribute('data-chosen', label.node === chosen && chosen >= 0);
			}
		let fading = false;
		for (const [key, item] of pool) {
			const node = web.index.get(key);
			const at = kept.has(key) ? wanted.find((w) => w.key === key) : undefined;
			if (at) item.element.style.transform = `translate(${at.x.toFixed(1)}px, ${at.y.toFixed(1)}px) translate(-50%)`;
			else {
				if (!item.until) {
					item.until = now + 240;
					item.element.removeAttribute('data-on');
				} else if (now > item.until) {
					item.element.remove();
					pool.delete(key);
					continue;
				}
				fading = true;
				if (node !== undefined) item.element.style.transform = `translate(${screen[node * 4]!.toFixed(1)}px, ${(screen[node * 4 + 1]! + screen[node * 4 + 2]! + 4).toFixed(1)}px) translate(-50%)`;
			}
		}
		return fading;
	}
	/** The beads that a name should not cover, unless it has no other room. */
	private large(chosen: number): Label[] {
		const { screen, light } = this;
		const focused = light.focus.length > 0;
		const out: Label[] = [];
		for (let i = 0; i < light.shown.length && out.length < 300; i++) {
			const [x, y, r, far] = [screen[i * 4]!, screen[i * 4 + 1]!, screen[i * 4 + 2]!, screen[i * 4 + 3]!];
			if (r < 5 || far < 1 || !light.shown[i] || i === chosen || (focused && light.nodes[i] === AWAY) || x < 0 || y < 0 || x > this.width || y > this.height) continue;
			out.push({ key: this.web.nodes[i]!.id, x, y: y - r * 0.8, w: r * 1.6, h: r * 1.6 });
		}
		return out;
	}
	private report(): void {
		const i = this.pointed;
		if (i >= 0) this.on.glance({ node: i, x: this.screen[i * 4]!, y: this.screen[i * 4 + 1]!, r: this.screen[i * 4 + 2]! });
	}

	// --- Input ----------------------------------------------------------------------------------------

	private point(node: number, byKeyboard = false): void {
		if (node === this.pointed && byKeyboard === this.byKeyboard) return;
		this.pointed = node;
		this.byKeyboard = byKeyboard;
		this.canvas.style.cursor = node >= 0 && !byKeyboard ? 'pointer' : '';
		if (node < 0) this.on.glance(null);
		this.shine();
	}
	/** A name belongs to its record, so that a finger has more to hit. */
	private under(event: PointerEvent): number {
		const box = this.canvas.getBoundingClientRect();
		const [x, y] = [event.clientX - box.left, event.clientY - box.top];
		const found = hit(this.light, this.spots(), x, y, event.pointerType === 'mouse' ? 5 : 18);
		if (found >= 0) return found;
		for (const [key, { element, until }] of this.pool) {
			const r = element.getBoundingClientRect();
			const node = this.web.index.get(key);
			if (node !== undefined && !until && event.clientX >= r.left && event.clientX <= r.right && event.clientY >= r.top && event.clientY <= r.bottom) return node;
		}
		return -1;
	}
	private down(event: PointerEvent): void {
		if (event.pointerType === 'mouse' && this.fingers.size) return;
		this.travel = this.fingers.size ? TAP_PIXELS : 0;
		this.fingers.set(event.pointerId, { x: event.clientX, y: event.clientY });
		this.canvas.setPointerCapture(event.pointerId);
		this.swing = { yaw: 0, pitch: 0, at: event.timeStamp };
	}
	private move(event: PointerEvent): void {
		const from = this.fingers.get(event.pointerId);
		if (!from) {
			if (event.pointerType === 'mouse') this.point(this.under(event));
			return;
		}
		const [dx, dy] = [event.clientX - from.x, event.clientY - from.y];
		this.travel += Math.hypot(dx, dy);
		const other = [...this.fingers].find(([id]) => id !== event.pointerId)?.[1];
		this.fingers.set(event.pointerId, { x: event.clientX, y: event.clientY });
		if (this.travel < TAP_PIXELS) return;
		if (!this.byKeyboard) this.point(-1);
		if (other) {
			const box = this.canvas.getBoundingClientRect();
			const spread = (p: { x: number; y: number }) => Math.max(20, Math.hypot(p.x - other.x, p.y - other.y));
			this.pace = TIME.hand;
			this.pan(-dx / 2, -dy / 2);
			this.zoom(spread({ x: event.clientX, y: event.clientY }) / spread(from), (event.clientX + other.x) / 2 - box.left, (event.clientY + other.y) / 2 - box.top, TIME.hand);
		} else if (event.shiftKey || event.buttons & 2) {
			this.pace = TIME.hand;
			this.pan(-dx, -dy);
		} else {
			// One drag across the picture is a little more than half a turn.
			const full = 3.6 / Math.max(420, Math.min(this.width, this.height * 1.6));
			const [yaw, pitch] = [-dx * full, dy * full];
			const time = Math.max(1, event.timeStamp - this.swing.at) / 1000;
			this.swing = { yaw: mix(this.swing.yaw, yaw / time, 0.4), pitch: mix(this.swing.pitch, pitch / time, 0.4), at: event.timeStamp };
			this.turn(yaw, pitch, TIME.hand);
		}
	}
	private up(event: PointerEvent, done: boolean): void {
		if (!this.fingers.delete(event.pointerId) || this.fingers.size) return;
		if (this.travel >= TAP_PIXELS) {
			// It swings on a little, unless the hand rested first.
			if (done && event.timeStamp - this.swing.at < 60 && !this.still.matches) this.turn(this.swing.yaw * 0.16, this.swing.pitch * 0.1, 0.5);
			return;
		}
		if (!done || event.button) return;
		const node = this.under(event);
		this.on.select(node < 0 ? '' : this.web.nodes[node]!.id);
	}
	private wheel(event: WheelEvent): void {
		const box = this.canvas.getBoundingClientRect();
		const factor = Math.exp(-Math.max(-60, Math.min(60, event.deltaY * (event.deltaMode ? 16 : 1))) * (event.ctrlKey ? 0.012 : 0.0035));
		const moved = this.zoom(factor, event.clientX - box.left, event.clientY - box.top, 0.16);
		// At the end of the way the page scrolls again, but not in the same movement.
		if (moved) this.zoomed = event.timeStamp;
		if (moved || event.ctrlKey || event.timeStamp - this.zoomed < 400) event.preventDefault();
	}
	/** Moves the keyboard to the next record in this direction. Gives false when there is none. */
	walk(direction: Direction): boolean {
		const spots = this.spots();
		const chosen = this.web.index.get(this.look.selected) ?? -1;
		let from = this.pointed >= 0 ? this.pointed : chosen;
		if (from < 0 || !spots[from]) {
			// Start with the largest record near the middle.
			let least = Infinity;
			spots.forEach((s, i) => {
				if (!s || !this.light.shown[i]) return;
				const cost = Math.hypot(s.x - this.middle.x, s.y - this.middle.y) - this.sizes[i]! * 12;
				if (cost < least) [least, from] = [cost, i];
			});
			if (from < 0) return false;
			this.point(from, true);
			return true;
		}
		const to = step(this.web, this.light, spots, from, direction);
		if (to < 0) return false;
		this.point(to, true);
		// It follows only when the record comes near the edge.
		const { x, y } = spots[to]!;
		if (x < this.inset.left + 40 || x > this.width - 80 || y < 60 || y > this.height - 90) {
			this.pace = TIME.flight;
			this.pan(x - this.middle.x, y - this.middle.y, spots[to]!.far);
		}
		return true;
	}
	/** Selects the record of the keyboard. */
	enter(): void {
		if (this.pointed >= 0) this.on.select(this.web.nodes[this.pointed]!.id);
	}
}

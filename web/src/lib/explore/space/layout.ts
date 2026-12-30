/**
 * Finds a place in space, or in a plane, for each record. Linked records attract each other, all others keep their distance, and each
 * kind stays together. It uses no clock and no random number, so the same records always give the same picture.
 */
export type Body = {
	id: string;
	/** The kind, such as `Trips`. Its groups stay near each other. */
	area: string;
	/** A part of the area, such as the folder of a project, or an empty text. */
	group: string;
};
/** Two places in the list of bodies for each link. */
export type Pairs = Uint32Array;

const TICKS = 260;
/** How far apart linked records want to be. All other lengths follow from it. */
const LINK = 13;
/** Smaller groups stay with their area. */
const LEAST_GROUP = 4;
/** Above this ratio of size to distance, a crowd counts as one body. */
const THETA = 0.95;
/** Screens are wider than high, so the picture in space is too. The plane fills a phone as well. */
const FLAT = 0.72;

/** A number between 0 and 1 from a text. The next call for the same text gives another one. */
function dice(text: string): () => number {
	let h = 2166136261;
	for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 16777619);
	return () => {
		h = (h + 0x6d2b79f5) | 0;
		let t = Math.imul(h ^ (h >>> 15), 1 | h);
		t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
		return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
	};
}
/** A place inside a ball with the radius 1, or inside a disc. */
function inBall(roll: () => number, flat: boolean): [number, number, number] {
	for (;;) {
		const [x, y, z] = [roll() * 2 - 1, roll() * 2 - 1, flat ? 0 : roll() * 2 - 1];
		if (x * x + y * y + z * z <= 1) return [x, y, z];
	}
}
const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

/** The middle of each group. Groups with many links between them come next to each other. */
function centres(names: string[], areas: string[], sizes: number[], between: Map<number, number>, flat: boolean): Float64Array {
	const count = names.length;
	const at = new Float64Array(count * 3);
	// A crowd fills a ball in space and a disc in the plane.
	const root = flat ? Math.sqrt : Math.cbrt;
	const radius = sizes.map((n) => LINK * (flat ? 0.62 : 1.2) * root(n) + LINK * (flat ? 0.9 : 0.5));
	const reach = radius.reduce((sum, r) => Math.max(sum, r), 0) + LINK * (flat ? 0.5 : 1) * root(sizes.reduce((a, b) => a + b, 0));
	for (let i = 0; i < count; i++) {
		// The area sets the direction, so its groups start side by side.
		const [x, y, z] = inBall(dice(areas[i]!), flat);
		const [dx, dy, dz] = inBall(dice(names[i]!), flat);
		at.set([(x + dx * 0.35) * reach, (y + dy * 0.35) * reach * (flat ? 1 : FLAT), (z + dz * 0.35) * reach], i * 3);
	}
	for (let tick = 0; tick < 400; tick++) {
		const heat = 1 - tick / 400;
		for (let a = 0; a < count; a++)
			for (let b = a + 1; b < count; b++) {
				const [dx, dy, dz] = [at[b * 3]! - at[a * 3]!, at[b * 3 + 1]! - at[a * 3 + 1]!, at[b * 3 + 2]! - at[a * 3 + 2]!];
				const d = Math.sqrt(dx * dx + dy * dy + dz * dz) || 1e-6;
				const room = (radius[a]! + radius[b]!) * (flat ? 1.2 : 1.08);
				const links = between.get(a * count + b) ?? 0;
				const pull = areas[a] === areas[b] ? 0.12 : links ? 0.02 + 0.06 * (links / (links + 12)) : 0.004;
				const push = (d < room ? 0.42 : pull * heat) * ((d - room) / d) * 0.5;
				const [mine, theirs] = [sizes[b]! / (sizes[a]! + sizes[b]!), sizes[a]! / (sizes[a]! + sizes[b]!)];
				for (const [k, v] of [dx, dy, dz].entries()) {
					at[a * 3 + k]! += v * push * mine * 2;
					at[b * 3 + k]! -= v * push * theirs * 2;
				}
			}
		for (let i = 0; i < count; i++) at[i * 3 + 1]! *= 1 - (flat ? 0.001 : 0.012) * heat;
	}
	return at;
}

/** Eight parts in each cell, so that a far crowd costs as much as one body. */
class Crowd {
	private child = new Int32Array(0);
	private sum = new Float64Array(0);
	private cells = 0;
	private readonly stack = new Int32Array(512);
	private readonly sizes = new Float64Array(512);
	private low: [number, number, number] = [0, 0, 0];
	private side = 1;

	constructor(private readonly at: Float64Array) {}

	private cell(): number {
		if ((this.cells + 1) * 8 > this.child.length) {
			const room = Math.max(1024, this.cells * 2);
			const [child, sum] = [new Int32Array(room * 8), new Float64Array(room * 4)];
			child.set(this.child);
			sum.set(this.sum);
			[this.child, this.sum] = [child, sum];
		}
		this.child.fill(0, this.cells * 8, this.cells * 8 + 8);
		this.sum.fill(0, this.cells * 4, this.cells * 4 + 4);
		return this.cells++;
	}
	private add(cell: number, i: number): void {
		const { at, sum } = this;
		sum[cell * 4]! += at[i * 3]!;
		sum[cell * 4 + 1]! += at[i * 3 + 1]!;
		sum[cell * 4 + 2]! += at[i * 3 + 2]!;
		sum[cell * 4 + 3]! += 1;
	}
	build(): void {
		const { at } = this;
		const [low, high] = [[Infinity, Infinity, Infinity], [-Infinity, -Infinity, -Infinity]];
		for (let i = 0; i < at.length; i++) {
			const k = i % 3;
			if (at[i]! < low[k]!) low[k] = at[i]!;
			if (at[i]! > high[k]!) high[k] = at[i]!;
		}
		this.low = low as [number, number, number];
		this.side = Math.max(high[0]! - low[0]!, high[1]! - low[1]!, high[2]! - low[2]!, 1) * 1.0001;
		this.cells = 0;
		this.cell();
		for (let i = 0; i < at.length / 3; i++) this.insert(i);
	}
	private insert(i: number): void {
		const { at } = this;
		const [px, py, pz] = [at[i * 3]!, at[i * 3 + 1]!, at[i * 3 + 2]!];
		let [x, y, z] = this.low;
		let half = this.side / 2;
		let cell = 0;
		// Bodies in the same place would divide a cell for ever. From this depth on, they count only in the sum.
		for (let depth = 0; depth < 40; depth++) {
			this.add(cell, i);
			const part = (px >= x + half ? 1 : 0) | (py >= y + half ? 2 : 0) | (pz >= z + half ? 4 : 0);
			if (part & 1) x += half;
			if (part & 2) y += half;
			if (part & 4) z += half;
			half /= 2;
			const slot = cell * 8 + part;
			const there = this.child[slot]!;
			if (!there) {
				this.child[slot] = -(i + 1);
				return;
			}
			if (there > 0) cell = there;
			else {
				const next = this.cell();
				const j = -there - 1;
				this.child[slot] = next;
				this.add(next, j);
				const [jx, jy, jz] = [at[j * 3]!, at[j * 3 + 1]!, at[j * 3 + 2]!];
				this.child[next * 8 + ((jx >= x + half ? 1 : 0) | (jy >= y + half ? 2 : 0) | (jz >= z + half ? 4 : 0))] = -(j + 1);
				cell = next;
			}
		}
	}
	/** Pushes a body away from all others. The force falls with the distance. */
	push(i: number, strength: number, speed: Float64Array): void {
		const { at, child, sum, stack, sizes } = this;
		const [px, py, pz] = [at[i * 3]!, at[i * 3 + 1]!, at[i * 3 + 2]!];
		let [fx, fy, fz] = [0, 0, 0];
		let top = 1;
		stack[0] = 0;
		sizes[0] = this.side;
		while (top) {
			top--;
			const cell = stack[top]!;
			const size = sizes[top]!;
			for (let part = 0; part < 8; part++) {
				const there = child[cell * 8 + part]!;
				if (!there) continue;
				let [x, y, z, mass] = [0, 0, 0, 1];
				if (there < 0) {
					const j = -there - 1;
					if (j === i) continue;
					x = at[j * 3]!;
					y = at[j * 3 + 1]!;
					z = at[j * 3 + 2]!;
				} else {
					mass = sum[there * 4 + 3]!;
					x = sum[there * 4]! / mass;
					y = sum[there * 4 + 1]! / mass;
					z = sum[there * 4 + 2]! / mass;
				}
				const [dx, dy, dz] = [px - x, py - y, pz - z];
				const square = dx * dx + dy * dy + dz * dz;
				if (there > 0 && (size / 2) * (size / 2) > THETA * THETA * square) {
					stack[top] = there;
					sizes[top++] = size / 2;
					continue;
				}
				const force = (strength * mass) / (square + 9);
				fx += dx * force;
				fy += dy * force;
				fz += dz * force;
			}
		}
		speed[i * 3]! += fx;
		speed[i * 3 + 1]! += fy;
		speed[i * 3 + 2]! += fz;
	}
}

/**
 * Three numbers for each body, around zero. In the plane the third one is 0.
 * The order of the bodies and of the links does not change a place.
 */
export function settle(bodies: Body[], pairs: Pairs, flat = false): Float32Array {
	const count = bodies.length;
	const order = bodies.map((_, i) => i).sort((a, b) => compare(bodies[a]!.id, bodies[b]!.id));
	const rank = new Uint32Array(count);
	order.forEach((body, place) => (rank[body] = place));

	const crowd = new Map<string, number>();
	const own = (b: Body) => `${b.area}\n${b.group}`;
	for (const b of bodies) crowd.set(own(b), (crowd.get(own(b)) ?? 0) + 1);
	const nameOf = (b: Body) => (b.group && crowd.get(own(b))! >= LEAST_GROUP ? own(b) : `${b.area}\n`);
	const names = [...new Set(bodies.map(nameOf))].sort(compare);
	const place = new Map(names.map((name, i) => [name, i]));
	const cluster = order.map((i) => place.get(nameOf(bodies[i]!))!);
	const sizes = names.map(() => 0);
	for (const c of cluster) sizes[c]!++;

	// The same link twice, or in the other direction, is one link.
	const lines = new Set<number>();
	for (let i = 0; i < pairs.length; i += 2) {
		const [a, b] = [rank[pairs[i]!]!, rank[pairs[i + 1]!]!];
		if (a !== b) lines.add(Math.min(a, b) * count + Math.max(a, b));
	}
	const links = [...lines].sort((a, b) => a - b).map((key) => [Math.floor(key / count), key % count] as const);
	const degree = new Uint32Array(count);
	const between = new Map<number, number>();
	for (const [a, b] of links) {
		degree[a]!++;
		degree[b]!++;
		const [p, q] = [cluster[a]!, cluster[b]!];
		if (p !== q) between.set(Math.min(p, q) * names.length + Math.max(p, q), (between.get(Math.min(p, q) * names.length + Math.max(p, q)) ?? 0) + 1);
	}
	const middle = centres(names, names.map((n) => n.split('\n')[0]!), sizes, between, flat);

	const at = new Float64Array(count * 3);
	const speed = new Float64Array(count * 3);
	/** How strongly each record wants to the middle of its group. In the plane it differs, so a group is dense inside and thin at its edge. */
	const home = new Float64Array(count).fill(0.14);
	for (let i = 0; i < count; i++) {
		const c = cluster[i]!;
		const roll = dice(bodies[order[i]!]!.id);
		const [x, y, z] = inBall(roll, flat);
		if (flat) home[i] = 0.09 + 0.26 * roll() ** 2;
		const reach = LINK * (flat ? 0.55 * Math.sqrt(sizes[c]!) : 0.8 * Math.cbrt(sizes[c]!));
		at.set([middle[c * 3]! + x * reach, middle[c * 3 + 1]! + y * reach, middle[c * 3 + 2]! + z * reach], i * 3);
	}
	const tree = new Crowd(at);
	for (let tick = 0; tick < TICKS; tick++) {
		const heat = (1 - tick / TICKS) ** 1.6;
		for (const [a, b] of links) {
			const [dx, dy, dz] = [at[b * 3]! - at[a * 3]!, at[b * 3 + 1]! - at[a * 3 + 1]!, at[b * 3 + 2]! - at[a * 3 + 2]!];
			const d = Math.sqrt(dx * dx + dy * dy + dz * dz) || 1e-6;
			// A link to another group shows where it leads. It does not tear the groups apart.
			const same = cluster[a] === cluster[b];
			const pull = ((d - LINK) / d) * heat * (same ? 0.7 : flat ? 0.065 : 0.05) / Math.min(degree[a]!, degree[b]!);
			const share = degree[a]! / (degree[a]! + degree[b]!);
			for (let k = 0; k < 3; k++) {
				const v = (k === 0 ? dx : k === 1 ? dy : dz) * pull;
				speed[a * 3 + k]! += v * (1 - share);
				speed[b * 3 + k]! -= v * share;
			}
		}
		tree.build();
		for (let i = 0; i < count; i++) tree.push(i, (flat ? 4.5 : 7) * heat, speed);
		for (let i = 0; i < count; i++) {
			const c = cluster[i]!;
			for (let k = 0; k < 3; k++) {
				speed[i * 3 + k]! += (middle[c * 3 + k]! - at[i * 3 + k]!) * home[i]! * heat;
				speed[i * 3 + k]! *= 0.55;
				at[i * 3 + k]! += speed[i * 3 + k]!;
			}
		}
	}

	const mean = [0, 0, 0];
	for (let i = 0; i < at.length; i++) mean[i % 3]! += at[i]! / (count || 1);
	const out = new Float32Array(count * 3);
	for (let i = 0; i < count; i++) for (let k = 0; k < 3; k++) out[order[i]! * 3 + k] = at[i * 3 + k]! - mean[k]!;
	return out;
}

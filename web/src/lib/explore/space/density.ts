import {
	AddEquation, BufferAttribute, Camera, ClampToEdgeWrapping, CustomBlending, GLSL3, HalfFloatType, InstancedBufferAttribute, InstancedBufferGeometry, LinearFilter, Mesh, OneFactor,
	OneMinusSrcAlphaFactor, PlaneGeometry, RawShaderMaterial, RGBAFormat, Scene, WebGLRenderTarget, type IUniform, type WebGLRenderer
} from 'three';
import { SHEET_FRAGMENT, SHEET_VERTEX, SPLAT_FRAGMENT, SPLAT_VERTEX } from './shaders.js';

/** How far one record spreads its colour, in the units of the layout. Neighbours stand about 11 apart. */
const SPREAD = 13;
/** Pixels of the texture along its longer side. The areas are soft, so they need no more. */
const TEXELS = 640;

/** The density at each record: how many others are near it. A few very dense places do not make all others look empty. */
export function crest(places: Float32Array, spread = SPREAD): number {
	const count = places.length / 3;
	const sums = new Float32Array(count);
	const reach = 9 * spread * spread;
	for (let a = 0; a < count; a++) {
		sums[a]! += 1;
		for (let b = a + 1; b < count; b++) {
			const [dx, dy] = [places[a * 3]! - places[b * 3]!, places[a * 3 + 1]! - places[b * 3 + 1]!];
			const square = dx * dx + dy * dy;
			if (square > reach) continue;
			const near = Math.exp(-square / (2 * spread * spread));
			sums[a]! += near;
			sums[b]! += near;
		}
	}
	return Math.max(2.2, sums.sort()[Math.floor(count * 0.9)] ?? 1);
}

/** The record of a group with the most others of it around it. */
export function heartOf(members: number[], places: Float32Array): number {
	let [best, most] = [members[0]!, -1];
	for (const a of members) {
		let sum = 0;
		for (const b of members) sum += Math.exp(-((places[a * 3]! - places[b * 3]!) ** 2 + (places[a * 3 + 1]! - places[b * 3 + 1]!) ** 2) / (8 * SPREAD * SPREAD));
		if (sum > most) [best, most] = [a, sum];
	}
	return best;
}

/**
 * The soft areas under the flat graph. Each record adds a blurred spot of its colour to a texture, and one sheet draws
 * that texture with contour lines. The texture stands still in the plane, so moving the view costs one large quad.
 */
export class Density {
	private readonly target: WebGLRenderTarget;
	private readonly splats: RawShaderMaterial;
	private readonly scene = new Scene();
	private readonly nowhere = new Camera();
	private spots?: Mesh<InstancedBufferGeometry>;
	readonly sheet: Mesh<PlaneGeometry, RawShaderMaterial>;

	private constructor(private readonly uniforms: Record<string, IUniform>) {
		this.target = new WebGLRenderTarget(1, 1, { type: HalfFloatType, format: RGBAFormat, minFilter: LinearFilter, magFilter: LinearFilter, wrapS: ClampToEdgeWrapping, wrapT: ClampToEdgeWrapping, depthBuffer: false });
		Object.assign(uniforms, { uDensity: { value: this.target.texture }, uBounds: { value: [0, 0, 1, 1] }, uSpread: { value: SPREAD }, uCrest: { value: 1 }, uTexel: { value: [1, 1] } });
		const material = (vertexShader: string, fragmentShader: string, blendDst: typeof OneFactor | typeof OneMinusSrcAlphaFactor) =>
			new RawShaderMaterial({ glslVersion: GLSL3, vertexShader, fragmentShader, uniforms, transparent: true, depthTest: false, depthWrite: false, blending: CustomBlending, blendEquation: AddEquation, blendSrc: OneFactor, blendDst });
		this.splats = material(SPLAT_VERTEX, SPLAT_FRAGMENT, OneFactor);
		this.sheet = new Mesh(new PlaneGeometry(2, 2), material(SHEET_VERTEX, SHEET_FRAGMENT, OneMinusSrcAlphaFactor));
		this.sheet.frustumCulled = false;
		this.sheet.renderOrder = -1;
	}
	/** Nothing without a texture that can add up fractions. The points then stand without areas. */
	static on(renderer: WebGLRenderer, uniforms: Record<string, IUniform>): Density | undefined {
		return renderer.extensions.has('EXT_color_buffer_float') || renderer.extensions.has('EXT_color_buffer_half_float') ? new Density(uniforms) : undefined;
	}
	setPlaces(places: Float32Array): void {
		const count = places.length / 3;
		const [low, high] = [[Infinity, Infinity], [-Infinity, -Infinity]] as [number[], number[]];
		for (let i = 0; i < count; i++)
			for (const k of [0, 1]) {
				low[k] = Math.min(low[k]!, places[i * 3 + k]!);
				high[k] = Math.max(high[k]!, places[i * 3 + k]!);
			}
		const [x, y] = [0, 1].map((k) => (count ? (low[k]! + high[k]!) / 2 : 0)) as [number, number];
		const [w, h] = [0, 1].map((k) => (count ? (high[k]! - low[k]!) / 2 : 0) + SPREAD * 3.4) as [number, number];
		const fine = TEXELS / Math.max(w, h);
		this.target.setSize(Math.round(w * fine), Math.round(h * fine));
		this.uniforms.uBounds!.value = [x, y, w, h];
		this.uniforms.uTexel!.value = [1 / this.target.width, 1 / this.target.height];
		this.uniforms.uCrest!.value = crest(places);
		this.spots?.geometry.dispose();
		this.spots?.removeFromParent();
		const geometry = new InstancedBufferGeometry();
		geometry.setAttribute('position', new BufferAttribute(new Float32Array([-1, -1, 0, 1, -1, 0, -1, 1, 0, 1, 1, 0]), 3));
		geometry.setIndex([0, 1, 2, 2, 1, 3]);
		geometry.setAttribute('aNode', new InstancedBufferAttribute(Float32Array.from({ length: count }, (_, i) => i), 1));
		geometry.instanceCount = count;
		this.spots = new Mesh(geometry, this.splats);
		this.spots.frustumCulled = false;
		this.scene.add(this.spots);
	}
	/** Adds up the spots again. Only new places, colours or light need it. */
	collect(renderer: WebGLRenderer): void {
		renderer.setRenderTarget(this.target);
		renderer.render(this.scene, this.nowhere);
		renderer.setRenderTarget(null);
	}
	dispose(): void {
		this.spots?.geometry.dispose();
		this.splats.dispose();
		this.sheet.geometry.dispose();
		this.sheet.material.dispose();
		this.target.dispose();
	}
}

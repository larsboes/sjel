import type { Look } from './layers.js';

/** The marks and the clusters are drawn here once and then live in the memory of the graphics card, so thousands of them move smoothly. */
const RATIO = 3;
type Sign = { width: number; height: number; data: Uint8ClampedArray };
export const SIGN_RATIO = RATIO;

function draw(size: number, paint: (ctx: CanvasRenderingContext2D) => void): Sign {
	const canvas = document.createElement('canvas');
	canvas.width = canvas.height = size * RATIO;
	const ctx = canvas.getContext('2d', { willReadFrequently: true })!;
	ctx.scale(RATIO, RATIO);
	ctx.translate(size / 2, size / 2);
	paint(ctx);
	const { width, height, data } = ctx.getImageData(0, 0, canvas.width, canvas.height);
	return { width, height, data };
}
const disc = (ctx: CanvasRenderingContext2D, radius: number) => {
	ctx.beginPath();
	ctx.arc(0, 0, radius, 0, Math.PI * 2);
};
const shade = (ctx: CanvasRenderingContext2D, dark: boolean, blur: number) => {
	ctx.shadowColor = dark ? 'rgba(0,0,0,0.68)' : 'rgba(10,38,46,0.28)';
	ctx.shadowBlur = blur * RATIO;
	ctx.shadowOffsetY = 2 * RATIO;
};
const still = (ctx: CanvasRenderingContext2D) => (ctx.shadowColor = 'transparent');

export type Face = { icon: string; colour: string; look: Look; dark: boolean; chosen: boolean; number?: string };
/** A round mark: full for what is certain, a broken ring for what is open or approximate. */
export function markSign({ icon, colour, look, dark, chosen, number }: Face): Sign {
	const paper = dark ? '#122227' : '#ffffff';
	const radius = chosen ? 15 : 11.5;
	return draw(chosen ? 60 : 36, (ctx) => {
		if (chosen) {
			ctx.globalAlpha = 0.16;
			ctx.fillStyle = colour;
			disc(ctx, 27);
			ctx.fill();
			ctx.globalAlpha = 0.36;
			ctx.lineWidth = 1.5;
			ctx.strokeStyle = colour;
			disc(ctx, 21.5);
			ctx.stroke();
			ctx.globalAlpha = 1;
		}
		const full = look === 'filled' || chosen;
		if (look === 'faint' && !chosen) ctx.globalAlpha = 0.72;
		shade(ctx, dark, 4);
		disc(ctx, radius + 2);
		ctx.fillStyle = paper;
		ctx.fill();
		still(ctx);
		if (full) {
			disc(ctx, radius);
			ctx.fillStyle = colour;
			ctx.fill();
			// Light from above, as on the glass of the page.
			const light = ctx.createLinearGradient(0, -radius, 0, radius);
			light.addColorStop(0, 'rgba(255,255,255,0.22)');
			light.addColorStop(0.6, 'rgba(255,255,255,0)');
			ctx.fillStyle = light;
			ctx.fill();
		} else {
			disc(ctx, radius);
			ctx.lineWidth = 1.8;
			ctx.strokeStyle = colour;
			if (look === 'dashed') ctx.setLineDash([(Math.PI * 2 * radius) / 24 + 0.6, (Math.PI * 2 * radius) / 24 - 0.6]);
			ctx.stroke();
			ctx.setLineDash([]);
		}
		const ink = full ? (dark ? '#0b1b20' : '#ffffff') : colour;
		if (number) {
			ctx.fillStyle = ink;
			ctx.font = `700 ${number.length > 2 ? 10 : chosen ? 15 : 13}px system-ui, sans-serif`;
			ctx.textAlign = 'center';
			ctx.textBaseline = 'middle';
			ctx.fillText(number, 0, 0.5);
			return;
		}
		const size = chosen ? 18 : 14;
		ctx.scale(size / 24, size / 24);
		ctx.translate(-12, -12);
		ctx.strokeStyle = ink;
		ctx.lineWidth = 2.3;
		ctx.lineCap = ctx.lineJoin = 'round';
		ctx.stroke(new Path2D(icon));
	});
}

/** How many records are here, with a ring that shows of which kinds. */
export function clusterSign(parts: { colour: string; count: number }[], dark: boolean): Sign {
	const total = parts.reduce((sum, part) => sum + part.count, 0);
	const radius = 15 + Math.min(9, Math.log2(total) * 1.6);
	return draw(68, (ctx) => {
		shade(ctx, dark, 5);
		disc(ctx, radius + 2.5);
		ctx.fillStyle = dark ? 'rgba(18,34,39,0.96)' : 'rgba(255,255,255,0.97)';
		ctx.fill();
		still(ctx);
		const shown = parts.filter((part) => part.count);
		const gap = shown.length > 1 ? 0.13 : 0;
		let from = -Math.PI / 2;
		ctx.lineWidth = 3.2;
		ctx.lineCap = shown.length > 1 ? 'round' : 'butt';
		for (const { colour, count } of shown) {
			const to = from + (count / total) * Math.PI * 2;
			ctx.beginPath();
			ctx.arc(0, 0, radius, from + gap, Math.max(from + gap + 0.02, to - gap));
			ctx.strokeStyle = colour;
			ctx.stroke();
			from = to;
		}
		ctx.fillStyle = dark ? '#eef6f6' : '#12292e';
		ctx.font = `680 ${total > 99 ? 12 : 13.5}px system-ui, sans-serif`;
		ctx.textAlign = 'center';
		ctx.textBaseline = 'middle';
		ctx.fillText(String(total), 0, 0.5);
	});
}

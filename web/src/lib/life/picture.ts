/** Makes the two copies of a picture in the browser. A new drawing has no position, camera or time in it. */
import { LONGEST_SIDE } from './sizes.js';

export type Shrunk = { large: Blob; small: Blob; ratio: number; preview: HTMLCanvasElement };

function draw(image: ImageBitmap, longest: number): HTMLCanvasElement {
	const scale = Math.min(1, longest / Math.max(image.width, image.height));
	const canvas = document.createElement('canvas');
	canvas.width = Math.max(1, Math.round(image.width * scale));
	canvas.height = Math.max(1, Math.round(image.height * scale));
	const context = canvas.getContext('2d')!;
	// A JPEG has no clear parts. They would turn black.
	context.fillStyle = '#ffffff';
	context.fillRect(0, 0, canvas.width, canvas.height);
	context.imageSmoothingQuality = 'high';
	context.drawImage(image, 0, 0, canvas.width, canvas.height);
	return canvas;
}
const jpeg = (canvas: HTMLCanvasElement) =>
	new Promise<Blob>((resolve, reject) => canvas.toBlob((blob) => (blob ? resolve(blob) : reject(new Error('No picture came out.'))), 'image/jpeg', 0.85));

/** Null when the browser cannot read the file as a picture. */
export async function shrink(file: Blob): Promise<Shrunk | null> {
	const image = await createImageBitmap(file).catch(() => null);
	if (!image) return null;
	try {
		const preview = draw(image, LONGEST_SIDE.small);
		const [large, small] = await Promise.all([jpeg(draw(image, LONGEST_SIDE.large)), jpeg(preview)]);
		return { large, small, preview, ratio: image.height / image.width };
	} catch {
		return null;
	} finally {
		image.close();
	}
}

/** The ID of the stored picture, or a sentence for the owner. A second try stores nothing twice. */
export async function upload({ large, small }: Shrunk): Promise<{ id: string } | { problem: string }> {
	const put = async (method: string, path: string, body: Blob) => {
		const response = await fetch(path, { method, headers: { 'Content-Type': 'image/jpeg', 'X-Sjel': '1' }, body });
		const answer = (await response.json()) as { id?: string; error?: string };
		if (!response.ok || !answer.id) throw new Error(answer.error ?? 'The picture was not saved.');
		return answer.id;
	};
	try {
		const id = await put('POST', '/api/life/pictures', large);
		await put('PUT', `/api/life/pictures/${id}`, small);
		return { id };
	} catch (error) {
		return { problem: error instanceof TypeError || error instanceof SyntaxError ? 'No connection. The picture was not saved.' : (error as Error).message };
	}
}

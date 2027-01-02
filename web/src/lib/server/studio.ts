import { stepsOf, textOf } from '#lib/studio/plan.js';
import { exactly, filled, list, object, ShapeError, text, type Of, type Shape } from './shape.js';

/** What the page may send as a picture. A browser would run a script in an SVG. */
export const PICTURE_TYPES = ['image/webp', 'image/jpeg', 'image/png'];

const fields = object({ id: text, caption: filled, type: text, base64: filled });
const picture: Shape<Of<typeof fields>> = (value, path) => {
	const found = fields(value, path);
	if (!/^[0-9a-f]{16}$/.test(found.id)) throw new ShapeError(`${path}.id is not the ID of a picture.`);
	if (!PICTURE_TYPES.includes(found.type)) throw new ShapeError(`${path}.type is not a picture.`);
	return found;
};

/** `web/studio.ts` on the Mac makes it from the notes. */
export const studio = object({
	schema_version: exactly(1), generated: text, next: text, goal: text,
	sections: object({ steps: filled, questions: text, shape: text, order: text, result: text, tests: text, counts: text }),
	pictures: list(picture)
});
export type Studio = Of<typeof studio>;

export function studioPage({ next, goal, sections, pictures }: Studio) {
	const { steps, ...rest } = sections;
	return {
		next,
		goal: textOf(goal),
		steps: stepsOf(steps),
		sections: Object.fromEntries(Object.entries(rest).map(([name, markdown]) => [name, textOf(markdown)])) as Record<keyof typeof rest, ReturnType<typeof textOf>>,
		pictures: pictures.map(({ id, caption }) => ({ src: `/api/studio/pictures/${id}`, caption }))
	};
}

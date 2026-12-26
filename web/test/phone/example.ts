/**
 * The answers and the rules that the native apps test too, in this folder. `SJEL_WRITE_EXAMPLES=1 bun test src`
 * writes them again after a wanted change.
 */
import { expect } from 'bun:test';
import { join } from 'node:path';

export async function matchesExample(name: string, value: unknown): Promise<void> {
	const file = Bun.file(join(import.meta.dir, `${name}.json`));
	if (process.env.SJEL_WRITE_EXAMPLES) await Bun.write(file, `${JSON.stringify(value, null, '\t')}\n`);
	expect(JSON.parse(JSON.stringify(value))).toEqual(await file.json());
}

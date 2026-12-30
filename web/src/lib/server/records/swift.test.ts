import { expect, test } from 'bun:test';
import { SWIFT_FILE, swiftFields } from './swift.js';

test('the Swift apps have the same kinds and fields', async () => {
	expect(await Bun.file(SWIFT_FILE).text()).toBe(swiftFields());
});

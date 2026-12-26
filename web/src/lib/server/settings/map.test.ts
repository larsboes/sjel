import { Database } from 'bun:sqlite';
import { expect, test } from 'bun:test';
import { migrate } from '../database.js';
import { mapKeySaved, mapSettings, saveMapKey } from './map.js';
import { settings } from './migrations.js';

const INVENTED = `invented-${'x'.repeat(30)}`;

test('a key is saved, replaced and removed, and a wrong one changes nothing', () => {
	const db = new Database(':memory:', { strict: true });
	migrate(db, [settings]);
	expect([mapSettings(db), mapKeySaved(db)]).toEqual([null, null]);
	saveMapKey(db, { value: ` ${INVENTED}\n` }, new Date(0));
	expect(mapSettings(db)?.browserKey).toBe(INVENTED);
	expect(mapKeySaved(db)).toBe('1970-01-01T00:00:00.000Z');
	for (const body of [null, {}, { value: '' }, { value: 'short' }, { value: `${INVENTED} ${INVENTED}` }, { value: 5 }, [INVENTED]]) {
		let message = '';
		try {
			saveMapKey(db, body);
		} catch (error) {
			message = (error as Error).message;
		}
		expect(message).toStartWith('This does not look like a Google key');
		expect(message).not.toContain('short');
	}
	expect(mapSettings(db)?.browserKey).toBe(INVENTED);
	saveMapKey(db, { value: `${INVENTED}2` });
	expect(mapSettings(db)?.browserKey).toBe(`${INVENTED}2`);
	expect(saveMapKey(db, { value: null })).toEqual({ saved: null });
	expect(mapSettings(db)).toBeNull();
});

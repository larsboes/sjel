import { expect, test } from 'bun:test';
import { skyAt } from './sky.js';

test('the sky changes at 5, 10, 17 and 22', () => {
	expect(['04:59', '05:00', '09:59', '10:00', '16:59', '17:00', '21:59', '22:00'].map(skyAt)).toEqual([
		'night', 'morning', 'morning', 'day', 'day', 'evening', 'evening', 'night'
	]);
});

import { expect, test } from 'bun:test';
import { Typed } from './typed.js';

/** Only the parts of a field that `Typed` reads. */
const field = (type: string, value: string, { form = false, search = false } = {}) =>
	({ type, value, isConnected: true, form: form ? {} : null, closest: () => (search ? {} : null) }) as unknown as HTMLInputElement;

test('words wait until the page empties their field or takes it away', () => {
	const typed = new Typed();
	expect(typed.any).toBe(false);
	const name = field('text', 'Oil the door');
	typed.note(name);
	expect(typed.any).toBe(true);
	// The save empties the field.
	name.value = '';
	expect(typed.any).toBe(false);
	// The owner empties it. That is a change too.
	typed.note(name);
	expect(typed.any).toBe(true);
	Object.assign(name, { isConnected: false });
	expect(typed.any).toBe(false);
	const other = field('textarea', 'A heron');
	typed.note(other);
	typed.clear();
	expect(typed.any).toBe(false);
});

test('a tick, a search and a filter hold nothing back, and a choice inside a form does', () => {
	const typed = new Typed();
	for (const one of [field('checkbox', 'on'), field('range', '2030'), field('select-one', 'now'), field('search', 'heron'), field('select-one', 'Lisbon', { form: true, search: true })]) typed.note(one);
	typed.note(null);
	typed.note({} as EventTarget);
	expect(typed.any).toBe(false);
	typed.note(field('select-one', 'done', { form: true }));
	expect(typed.any).toBe(true);
});

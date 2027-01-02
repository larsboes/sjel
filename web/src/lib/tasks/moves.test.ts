import { expect, test } from 'bun:test';
import { byNext, type OpenTask } from '#lib/server/overview/tasks.js';
import { MOVES } from './moves.js';

const TODAY = '2030-01-10';
const NOW = Date.parse(`${TODAY}T12:00:00Z`);
const task = (more: Partial<OpenTask>): OpenTask => ({ path: 'Shed/Paint', title: 'Paint', project: 'Shed', folder: null, href: '/tasks/1', priority: 3, due: null, doing: false, repeat: null, record: { id: '1', revision: 'a' }, ...more });
/** The list of a task after a move, as the server sorts it. */
function listAfter(move: 'now' | 'next' | 'later', before: OpenTask) {
	const { priority, due = before.due, status }: Record<string, string | null> = MOVES[move].values({ title: before.title, day: before.due, doing: before.doing }, TODAY);
	const after = { ...before, priority: ['now', 'soon', 'later'].indexOf(priority!) + 1, due: due || null, doing: status ? false : before.doing };
	return byNext([after], NOW).find(({ tasks }) => tasks.length)!.name;
}

test('a move always reaches its list, also for a late task and for one in progress', () => {
	for (const before of [task({}), task({ due: '2030-01-08' }), task({ due: TODAY }), task({ due: '2030-01-17' }), task({ due: '2030-02-20' }), task({ doing: true, priority: 1, due: '2030-01-08' })]) {
		expect(listAfter('now', before)).toBe('Now');
		expect(listAfter('next', before)).toBe('Next');
		expect(listAfter('later', before)).toBe('Later');
	}
});

test('a day that fits stays', () => {
	expect(MOVES.later.values({ title: '', day: '2030-01-18', doing: false }, TODAY)).toEqual({ priority: 'later' });
	expect(MOVES.next.values({ title: '', day: '2030-01-11', doing: false }, TODAY)).toEqual({ priority: 'soon' });
	expect(MOVES.later.values({ title: '', day: '2030-01-17', doing: false }, TODAY)).toEqual({ priority: 'later', due: '' });
});

import { formatAge, formatTime, parseTime } from '#lib/overview-time.js';
import { baseMaps, type BaseMap } from '../maps/files.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { loadAll, type Measured } from '../overview/views.js';

export type Source = { name: string; label: string; count: number | null; unit: string; state: 'ok' | 'old' | 'missing' | 'unreadable'; age: string; time: string; href?: string };

/** What the homelab keeps from the Mac: how much, how old and whether it is good. They have no position, so the map never pins them. */
export function sources(snapshots: SnapshotStore, mapsDir: string): { sources: Source[]; maps: BaseMap[] } {
	const all = loadAll(snapshots);
	const films = snapshots.get('films');
	const at = films.state === 'ok' ? parseTime(films.data.generated) : null;
	const maps = baseMaps(mapsDir);
	const from = (name: Measured, count: number | undefined, [one, more]: [string, string], href?: string): Source => {
		const { label, state, age, time } = all.freshness(name);
		return { name, label, count: count ?? null, unit: count === 1 ? one : more, state, age, time, href };
	};
	return {
		maps,
		sources: [
			{
				name: 'films', label: 'Film index', count: films.state === 'ok' ? films.data.films.length : null, unit: films.state === 'ok' && films.data.films.length === 1 ? 'film' : 'films',
				state: films.state, age: at === null ? '' : formatAge(at, Date.now()), time: at === null ? '' : formatTime(at)
			},
			from('stars', all.stars?.repositories.length, ['repository', 'repositories'], '/tools/repositories'),
			from('stack', all.stack?.technologies.length, ['technology', 'technologies'], '/tools'),
			from('decisions', all.decisions?.action_items.length, ['decision', 'decisions'], '/security'),
			from('notes', all.notes?.notes.length, ['note', 'notes'], '/projects'),
			from('tasks', all.tasks?.tasks.length, ['task', 'tasks'], '/tasks'),
			from('nightly', all.nightly?.failed.length, ['failed check', 'failed checks']),
			from('finance', undefined, ['', ''], '/finance'),
			from('machine', all.machine?.services.length, ['service', 'services'], '/mac'),
			from('storage', all.storage?.rows.length, ['folder', 'folders'], '/mac')
		]
	};
}

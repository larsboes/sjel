import type { Atlas } from '#lib/atlas/types.js';
import type { Live } from '#lib/atlas/live.js';
import { activityOf } from '../activity/activity.js';
import { health } from '../overview/health.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { freshness, isMeasured } from '../overview/views.js';
import { liveOf } from './live.js';

const NOTHING: Atlas = { entities: [], relations: [], flows: [] };

/** The atlas from the Mac. All of its content is private, so this repository has only an invented one for the demo. */
export function loadAtlas(snapshots: SnapshotStore): { atlas: Atlas; state: 'ok' | 'missing' | 'unreadable' } {
	const found = snapshots.get('atlas');
	return found.state === 'ok' ? { atlas: found.data.files, state: 'ok' } : { atlas: NOTHING, state: found.state };
}

/** How the things on the map are now. Only names and states leave the server, and only what an entry asks for. */
export function loadLive(snapshots: SnapshotStore, atlas = loadAtlas(snapshots).atlas, now = Date.now()): Live | null {
	const { data, age } = activityOf(snapshots, now);
	return liveOf(atlas, {
		node: health(),
		activity: data && age.at ? { data, at: age.at } : null,
		freshness: (name) => (isMeasured(name) ? freshness(name, snapshots.get(name), now) : null)
	}, now);
}

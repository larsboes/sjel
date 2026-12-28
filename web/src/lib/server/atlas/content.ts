import type { Atlas } from '#lib/atlas/types.js';
import type { SnapshotStore } from '../overview/snapshots.js';

const NOTHING: Atlas = { entities: [], relations: [], flows: [] };

/** The atlas from the Mac. All of its content is private, so this repository has only an invented one for the demo. */
export function loadAtlas(snapshots: SnapshotStore): { atlas: Atlas; state: 'ok' | 'missing' | 'unreadable' } {
	const found = snapshots.get('atlas');
	return found.state === 'ok' ? { atlas: found.data.files, state: 'ok' } : { atlas: NOTHING, state: found.state };
}

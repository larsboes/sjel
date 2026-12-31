/** The copies on this device. The service worker stores each answer, so this only asks for a new one. */
import { COPY_PATH } from '../offline.js';

/** The copies that are on their way, and whether each has to be asked for again. */
const updating = new Map<string, boolean>();

export function keepCopy(path = COPY_PATH): void {
	if (!navigator.serviceWorker?.controller) return;
	// Start at once after a save. If another save lands during the fetch, refresh again in order.
	if (updating.has(path)) {
		updating.set(path, true);
		return;
	}
	updating.set(path, false);
	void fetch(path, { cache: 'no-store' }).catch(() => {}).finally(() => {
		const again = updating.get(path);
		updating.delete(path);
		if (again) keepCopy(path);
	});
}

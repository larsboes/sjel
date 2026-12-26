/** The one trip on this device. The service worker stores the answer, so this only asks for a new one. */
import { COPY_PATH } from '../offline.js';

let updating = false;
let again = false;

export function keepCopy(): void {
	if (!navigator.serviceWorker?.controller) return;
	// Start at once after a save. If another save lands during the fetch, refresh again in order.
	if (updating) {
		again = true;
		return;
	}
	updating = true;
	void fetch(COPY_PATH, { cache: 'no-store' }).catch(() => {}).finally(() => {
		updating = false;
		if (again) {
			again = false;
			keepCopy();
		}
	});
}

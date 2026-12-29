import { getApp } from '#lib/server/app.js';
import { loadAll } from '#lib/server/overview/views.js';

export function load() {
	const { snapshots } = getApp();
	const all = loadAll(snapshots);
	return {
		machine: all.machine,
		storage: all.storage,
		machineAge: all.freshness('machine'),
		storageAge: all.freshness('storage')
	};
}

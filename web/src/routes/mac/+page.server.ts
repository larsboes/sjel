import { packagePage } from '#lib/package-versions.js';
import { getApp } from '#lib/server/app.js';
import { loadAll } from '#lib/server/overview/views.js';

export function load() {
	const { snapshots } = getApp();
	const all = loadAll(snapshots);
	const known = new Set(all.stars?.packages.map((p) => p.id));
	return {
		machine: all.machine && {
			...all.machine,
			outdated: all.machine.outdated?.map((o) => {
				const id = `${o.kind === 'cask' ? 'cask' : 'brew'}:${o.name}`;
				return { ...o, page: known.has(id) ? packagePage(id) : '' };
			}) ?? null
		},
		inventory: all.stars !== null,
		storage: all.storage,
		machineAge: all.freshness('machine'),
		storageAge: all.freshness('storage')
	};
}

import { answerTo } from '#lib/server/answers/answers.js';
import { packagePage } from '#lib/package-versions.js';
import { reviewPackages } from '#lib/server/map/map.js';
import { getApp } from '#lib/server/app.js';
import { loadAll, security } from '#lib/server/overview/views.js';

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots);
	const data = all.decisions && security(all.decisions);
	const packages = reviewPackages(all.stars);
	const lookup = answerTo(db);
	const byName = Map.groupBy(all.stars?.packages ?? [], (pkg) => pkg.name.toLowerCase());
	const linksOf = (name: string) => {
		const matches = byName.get(name.toLowerCase());
		// Different ecosystems can use the same package name. Leave the choice to the owner.
		const pkg = matches?.length === 1 ? matches[0] : undefined;
		return {
			packageHref: pkg ? packagePage(pkg.id) : `/tools/packages?q=${encodeURIComponent(name)}`,
			mapHref: pkg ? `/map?view=drawing&at=${encodeURIComponent(`package:${pkg.id}`)}` : '',
			technology: pkg?.technology ?? ''
		};
	};
	return {
		firstPackage: packages[0]?.id,
		packageCount: packages.length,
		headline: all.decisions?.headline ?? '',
		security: data && {
			...data,
			items: data.items.map((item) => ({
				...item,
				saved: item.evidence ? (lookup(item) ?? null) : null
			})),
			fixes: data.fixes.map((fix) => ({ ...fix, ...linksOf(fix.package) })),
			waiting: data.waiting.map((fix) => ({ ...fix, ...linksOf(fix.package) })),
			projects: data.projects.map((project) => ({
				...project,
				mapHref: `/map?view=drawing&at=${encodeURIComponent(`project:${project.name}`)}`,
				updates: project.updates.map((u) => ({ ...u, ...linksOf(u.package) }))
			}))
		},
		age: all.freshness('decisions')
	};
}

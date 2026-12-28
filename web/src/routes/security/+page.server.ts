import { answerTo } from '#lib/server/answers/answers.js';
import { getApp } from '#lib/server/app.js';
import { loadAll, security } from '#lib/server/overview/views.js';

export function load() {
	const { db, snapshots } = getApp();
	const all = loadAll(snapshots);
	const data = all.decisions && security(all.decisions);
	const lookup = answerTo(db);
	const packageTech = new Map<string, string>();
	for (const pkg of all.stars?.packages ?? []) {
		if (pkg.technology) packageTech.set(pkg.name.toLowerCase(), pkg.technology);
	}
	const linksOf = (name: string) => ({
		packageHref: `/tools/packages?q=${encodeURIComponent(name)}`,
		technology: packageTech.get(name.toLowerCase()) ?? ''
	});
	return {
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
				mapHref: `/map?at=${encodeURIComponent(`project:${project.name}`)}`,
				updates: project.updates.map((u) => ({ ...u, ...linksOf(u.package) }))
			}))
		},
		age: all.freshness('decisions')
	};
}

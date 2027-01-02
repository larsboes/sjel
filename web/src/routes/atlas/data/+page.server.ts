import { AtlasIndex } from '#lib/atlas/model.js';
import { getApp } from '#lib/server/app.js';
import { loadAtlas } from '#lib/server/atlas/content.js';
import { dataModel, ontologyHealth } from '#lib/server/atlas/data.js';
import { kindLinks } from '#lib/server/atlas/kind-links.js';
import { model } from '#lib/server/records/model.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ url }) => {
	const { db, snapshots } = getApp();
	const { atlas } = loadAtlas(snapshots);
	const index = new AtlasIndex(atlas);
	return {
		model: dataModel(db),
		health: ontologyHealth(db),
		kinds: model(),
		/** It reads every record, so only its own view asks for it. */
		links: url.searchParams.get('view') === 'links' ? kindLinks(db, snapshots) : null,
		/** Every place on the map that keeps data, with who touches it. */
		stores: atlas.entities
			.filter((e) => e.kind === 'store')
			.map(({ id, name, summary }) => ({
				id,
				name,
				summary,
				facts: index.relations(id).map(({ title, items }) => ({ title, things: items.map(({ entity }) => ({ id: entity.id, name: entity.name })) }))
			}))
	};
};

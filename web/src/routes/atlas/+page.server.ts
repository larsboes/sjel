import { getApp } from '#lib/server/app.js';
import { loadAtlas } from '#lib/server/atlas/content.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = () => loadAtlas(getApp().snapshots);

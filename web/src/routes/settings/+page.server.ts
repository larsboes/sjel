import { getApp } from '#lib/server/app.js';
import { mapKeySaved } from '#lib/server/settings/map.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = ({ url }) => ({ saved: mapKeySaved(getApp().db), origin: url.origin });

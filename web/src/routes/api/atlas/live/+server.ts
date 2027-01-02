import { getApp } from '#lib/server/app.js';
import { loadLive } from '#lib/server/atlas/content.js';

/** How the things on the atlas are now. An open page asks for it every few seconds. */
export const GET = () => Response.json(loadLive(getApp().snapshots));

import { getApp } from '#lib/server/app.js';
import { loadAll } from '#lib/server/overview/views.js';
import { mapCopy } from './map.js';

export const GET = () => Response.json(mapCopy(loadAll(getApp().snapshots), Date.now()));

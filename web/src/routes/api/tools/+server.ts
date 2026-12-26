import { getApp } from '#lib/server/app.js';
import { loadAll } from '#lib/server/overview/views.js';
import { toolsCopy } from './tools.js';

export const GET = () => Response.json(toolsCopy(loadAll(getApp().snapshots), Date.now()));

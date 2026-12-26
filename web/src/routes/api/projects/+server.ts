import { getApp } from '#lib/server/app.js';
import { loadAll } from '#lib/server/overview/views.js';
import { projectsCopy } from './projects.js';

export const GET = () => Response.json(projectsCopy(loadAll(getApp().snapshots), Date.now()));

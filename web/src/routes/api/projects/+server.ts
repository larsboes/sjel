import { getApp } from '#lib/server/app.js';
import { recordTasks } from '#lib/server/overview/tasks.js';
import { loadAll } from '#lib/server/overview/views.js';
import { projectsCopy } from './projects.js';

export const GET = ({ url }: { url: URL }) => Response.json(projectsCopy(loadAll(getApp().snapshots, recordTasks(getApp().db, url.origin)), Date.now()));

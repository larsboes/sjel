import { getApp } from '#lib/server/app.js';
import { exportLife } from '#lib/server/life/export.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = () => Response.json(exportLife(getApp().db));

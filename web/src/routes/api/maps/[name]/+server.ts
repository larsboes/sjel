import { getApp } from '#lib/server/app.js';
import { mapFile } from '#lib/server/maps/files.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ params, request }) => mapFile(getApp().mapsDir, params.name, request);

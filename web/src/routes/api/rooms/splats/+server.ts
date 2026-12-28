import { getApp } from '#lib/server/app.js';
import { listSplats } from '#lib/server/rooms/splats.js';
import type { RequestHandler } from './$types.js';

/** What `web/send-scans` compares with the splats of the Mac. */
export const GET: RequestHandler = () => Response.json({ splats: listSplats(getApp().db) });

import { getApp } from '#lib/server/app.js';
import { ownParts } from '#lib/server/trips/service.js';
import type { RequestHandler } from './$types.js';

/** What the trip `except` can take over from the other trips. */
export const GET: RequestHandler = ({ url }) => Response.json(ownParts(getApp().db, url.searchParams.get('except') ?? ''));

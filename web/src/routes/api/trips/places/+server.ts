import { getApp } from '#lib/server/app.js';
import { searchPlaces } from '#lib/server/trips/vault.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ url }) =>
	Response.json(searchPlaces(getApp().db, url.searchParams.get('q') ?? ''));

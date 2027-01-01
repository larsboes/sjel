import { getApp } from '#lib/server/app.js';
import { answer } from '#lib/server/body.js';
import { readArranged } from '#lib/server/rooms/store.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ params: { flat, stamp }, url }) => answer(async () => readArranged(getApp().db, flat, stamp, url.searchParams.get('layout')));

import { getApp } from '#lib/server/app.js';
import { answer } from '#lib/server/body.js';
import { listRevisions } from '#lib/server/trips/service.js';
import type { RequestHandler } from './$types.js';

export const GET: RequestHandler = ({ params }) => answer(async () => listRevisions(getApp().db, params.id));

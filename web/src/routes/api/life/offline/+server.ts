import { getApp } from '#lib/server/app.js';
import { lifeCopy } from '#lib/server/life/views.js';

/** The service worker keeps this answer and the small pictures in it on the device. */
export const GET = () => Response.json(lifeCopy(getApp().db, Date.now()));

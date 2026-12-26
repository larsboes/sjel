import { getApp } from '#lib/server/app.js';
import { offlineCopy } from '#lib/server/trips/service.js';

/** The service worker keeps this answer on the device. Nothing else with personal data is stored there. */
export const GET = () => Response.json(offlineCopy(getApp().db, Date.now()));

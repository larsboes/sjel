import { readHours } from '#lib/hours.js';
import { ZONE } from '#lib/overview-time.js';
import { getApp } from '#lib/server/app.js';
import { readAllShared } from '#lib/server/records/store.js';
import { localTime } from '#lib/trips/time.js';

export const load = () => ({ today: localTime(Date.now(), ZONE).date, hours: readHours(readAllShared(getApp().db, 'hours')) });

import { getApp } from '#lib/server/app.js';
import { listRooms } from '#lib/server/rooms/store.js';
import type { PageServerLoad } from './$types.js';

export const load: PageServerLoad = () => ({ scans: listRooms(getApp().db) });

import { ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';

/** The page reads the chosen days from the address, so another week needs no answer of this load. */
export const load = () => ({ today: localTime(Date.now(), ZONE).date });

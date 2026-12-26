import { trains } from '#lib/server/journeys/rail.js';

/** Links to the train search show only while it answers. Every page has them, so this never waits for the search. */
export const load = () => ({ trains: trains.known() });

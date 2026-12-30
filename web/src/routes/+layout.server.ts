import { isScreen } from '#lib/screens/embedded.js';
import { trains } from '#lib/server/journeys/rail.js';

/** Links to the train search show only while it answers. Every page has them, so this never waits for the search. */
export const load = ({ request }) => ({ trains: trains.known(), screen: isScreen(request.headers.get('user-agent')) });

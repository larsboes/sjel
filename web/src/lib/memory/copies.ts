/** What the service worker and the page say to each other about a stored page. */

/** Pages that open without a network, as the device saw them last. None of their answers holds a person. */
export const KEPT = ['/explore/map', '/atlas', '/atlas/overview', '/projects', '/gear', '/gear/wishlist'];
/** When the server gave a stored answer, in Unix milliseconds: a header of the data and a `<meta>` of the page. */
export const COPIED = 'x-sjel-copied';

export const copiedAt = (value: string | null | undefined): number | null => (value && Number(value) > 0 ? Number(value) : null);

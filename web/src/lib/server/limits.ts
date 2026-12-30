/** The largest body of each write. The snapshots are about 0.3 MB, a bundle holds the text of its notes, a change of a trip a few fields. */
export const MAX_SNAPSHOT_BYTES = 4 * 1024 * 1024;
export const MAX_IMPORT_BYTES = 32 * 1024 * 1024;
export const MAX_TRIP_BYTES = 1024 * 1024;
/** A compressed splat has about 14 bytes for each point, so this holds two million. The server accepts no larger body. @alias */
export const MAX_SPLAT_BYTES = MAX_IMPORT_BYTES;

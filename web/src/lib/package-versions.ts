/** The page of a package. An id can hold a slash, such as `npm:@scope/name`. */
export const packagePage = (id: string) => `/tools/packages/${id.split('/').map(encodeURIComponent).join('/')}`;

/** A project may use the same release in several folders, or several releases at once. */
export function versionGroups(uses: { by: string; version: string }[]) {
	return [...Map.groupBy(uses, (use) => use.version.trim())].map(([version, rows]) => ({
		version,
		places: [...new Set(rows.map((use) => use.by))]
	}));
}

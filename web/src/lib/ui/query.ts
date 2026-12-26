const FIRST_ROWS = 50;
const MAX_ROWS = 2000;

/** The search and the filters of a list, from the address. */
export function listQuery(url: { searchParams: Pick<URLSearchParams, 'get'> }) {
	const get = (name: string) => url.searchParams.get(name)?.slice(0, 200) ?? '';
	const show = Number(get('show'));
	return {
		search: get('q').trim(),
		get,
		limit: Number.isInteger(show) && show > FIRST_ROWS ? Math.min(show, MAX_ROWS) : FIRST_ROWS
	};
}

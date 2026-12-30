/** A goal can keep its target after review. Only open goals belong in a new scenario. */
export function fundingTarget(fields: Record<string, unknown>): number | null {
	const amount = fields.target_eur;
	return (fields.status ?? 'open') === 'open' && typeof amount === 'number' && Number.isFinite(amount) && amount > 0 ? amount : null;
}

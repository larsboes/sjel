import type { Database } from 'bun:sqlite';
import { toNumber } from '#lib/finance-format.js';
import { isDate } from '#lib/trips/time.js';
import { hashOf } from '../records/import.js';
import type { FinanceSnapshot } from '../overview/finance.js';

/** What the securities were worth on one day, and what the units held on that day had cost. */
export type ValueDay = { day: string; value_eur: string; cost_eur: string | null; accounts: string; scope: string | null };

export function verifiedScope(worth: FinanceSnapshot['net_worth']) {
	const line = worth?.securities;
	if (!worth || !line || !isDate(line.as_of) || !line.accounts.length || line.missing.length || !line.value_eur.trim() || (toNumber(line.value_eur) ?? -1) < 0) return null;
	const accounts = worth.accounts.filter((a) => a.kind === 'securities');
	const ids = new Set(accounts.map((a) => a.id));
	if (ids.size !== accounts.length || ids.size !== line.accounts.length || new Set(line.accounts).size !== ids.size ||
		line.accounts.some((id) => !ids.has(id))) return null;
	if (accounts.some((a) => a.stale || a.as_of !== line.as_of || !a.value_eur?.trim() || toNumber(a.value_eur) === null)) return null;
	return hashOf(line.accounts.toSorted());
}

/**
 * Keeps one line for the day on which a broker last valued the securities, not for the day of the upload.
 * So a week without broker data adds nothing. A later upload for the same day replaces the line.
 */
export function recordDay(db: Database, { net_worth }: FinanceSnapshot, now = new Date()): void {
	const line = net_worth?.securities;
	if (!line?.as_of || !line.accounts.length) return;
	const day = line.as_of;
	const scope = verifiedScope(net_worth);
	db.transaction(() => {
		db.query(
			`insert into securities_days values (?, ?, ?, ?, ?) on conflict (day) do update
			set value_eur = excluded.value_eur, cost_eur = excluded.cost_eur, accounts = excluded.accounts, saved_at = excluded.saved_at`
		).run(day, line.value_eur, line.cost_eur, JSON.stringify(line.accounts), now.toISOString());
		if (scope) db.query('insert into securities_coverage values (?, ?)').run(day, scope);
	})();
}

export function valueHistory(db: Database): ValueDay[] {
	return db.query<ValueDay, []>(`select day, value_eur, cost_eur, accounts, scope
		from securities_days left join securities_coverage using (day) order by day`).all();
}

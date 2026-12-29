const eurFormat = new Intl.NumberFormat('de-DE', {
	style: 'currency',
	currency: 'EUR',
	minimumFractionDigits: 2,
	maximumFractionDigits: 2
});

const wholeEurFormat = new Intl.NumberFormat('de-DE', {
	style: 'currency',
	currency: 'EUR',
	minimumFractionDigits: 0,
	maximumFractionDigits: 0
});

export function toNumber(value: string | null | undefined): number | null {
	if (value == null || value === '') return null;
	const parsed = Number(value);
	return Number.isFinite(parsed) ? parsed : null;
}

export function formatEur(value: string | number | null | undefined, signed = false): string {
	const num = typeof value === 'number' ? value : toNumber(value);
	if (num == null) return 'Unknown';
	const formatted = eurFormat.format(signed ? Math.abs(num) : num);
	if (!signed) return formatted;
	if (num > 0) return `+${formatted}`;
	if (num < 0) return `−${formatted}`;
	return formatted;
}

export function formatWholeEur(value: string | number | null | undefined): string {
	const num = typeof value === 'number' ? value : toNumber(value);
	if (num == null) return '–';
	return wholeEurFormat.format(num);
}

export function formatPct(value: string | null | undefined): string {
	if (value == null || value === '') return '–';
	return `${value.endsWith('.0') ? value.slice(0, -2) : value}%`;
}

export function kindLabel(kind: string): string {
	if (kind === 'debt') return 'Debt accounts';
	return kind.charAt(0).toUpperCase() + kind.slice(1);
}

export function formatDay(day: string | null | undefined): string {
	if (!day) return 'no data yet';
	const parsed = new Date(`${day.slice(0, 10)}T12:00:00Z`);
	if (Number.isNaN(parsed.getTime())) return day;
	return parsed.toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' });
}

export function formatMonth(month: string): string {
	const parsed = new Date(`${month.slice(0, 7)}-15T12:00:00Z`);
	if (Number.isNaN(parsed.getTime())) return month;
	return parsed.toLocaleDateString('en-GB', { month: 'long', year: 'numeric' });
}

export function decisionTimeLeft(daysLeft: number | null, due: string | null): string {
	if (daysLeft == null) return due ? `Due ${formatDay(due)}` : 'No due date';
	if (daysLeft < 0) return `${Math.abs(daysLeft)} ${Math.abs(daysLeft) === 1 ? 'day' : 'days'} overdue`;
	if (daysLeft === 0) return 'Due today';
	return `${daysLeft} ${daysLeft === 1 ? 'day' : 'days'} left`;
}

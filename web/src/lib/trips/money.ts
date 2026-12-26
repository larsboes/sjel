/** Amounts are whole numbers in the smallest unit of their currency, so a sum is exact. */

export function isCurrency(value: unknown): value is string {
	return typeof value === 'string' && /^[A-Z]{3}$/.test(value);
}

/** 2 for EUR, 0 for JPY, 3 for KWD. */
export function decimals(currency: string): number {
	return new Intl.NumberFormat('en', { style: 'currency', currency }).resolvedOptions()
		.maximumFractionDigits!;
}

export function formatMoney(minor: number, currency: string, sign = false): string {
	const digits = decimals(currency);
	const whole = minor % 10 ** digits === 0;
	return new Intl.NumberFormat('en-GB', {
		style: 'currency',
		currency,
		minimumFractionDigits: whole ? 0 : digits,
		maximumFractionDigits: digits,
		signDisplay: sign ? 'exceptZero' : 'auto'
	})
		.format(minor / 10 ** digits)
		.replace('-', '−');
}

/** The text for an input field, such as `12.50`. */
export function editMoney(minor: number | null, currency: string): string {
	return minor === null ? '' : (minor / 10 ** decimals(currency)).toFixed(decimals(currency));
}

/**
 * Reads `12`, `12.5` and `12,50`. Null for an empty field. It refuses a thousands separator, because `1,234`
 * could mean two amounts.
 */
export function parseMoney(text: string, currency: string): number | null {
	const value = text.replace(/\s/g, '');
	if (!value) return null;
	const digits = decimals(currency);
	const match = /^(\d{1,10})(?:[.,](\d+))?$/.exec(value);
	if (!match) throw new Error('Write the amount as a number, such as 1250 or 12.50.');
	const fraction = match[2] ?? '';
	if (fraction.length > digits)
		throw new Error(
			digits
				? `${currency} has ${digits} decimals. Write 1250 without a separator for thousands.`
				: `${currency} has no decimals.`
		);
	return Number(match[1]! + fraction.padEnd(digits, '0'));
}

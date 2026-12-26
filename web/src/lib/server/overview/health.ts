import { readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { anything, exactly, integer, list, object, text } from '../shape.js';

const status = object({
	schema: exactly(1), generated: integer, failed_units: list(anything),
	services: list(object({ name: text, state: text }))
});

/** The node publishes only observations. Missing markers and a missing report are independent. */
export function health(folder = process.env.SJEL_STATUS_DIR) {
	if (!folder) return null;
	function marker(file: string) {
		try {
			const stat = statSync(join(folder!, file));
			return stat.isFile() ? stat.mtimeMs : null;
		} catch { return null; }
	}
	let report = null;
	try {
		const source = status(JSON.parse(readFileSync(join(folder, 'status.json'), 'utf8')), '');
		report = {
			at: source.generated * 1000, failures: source.failed_units.length,
			services: source.services.filter(({ name }) => name.startsWith('sjel-'))
		};
	} catch { /* No report does not mean all services are up. */ }
	return { report, backups: [
		{ label: 'USB backup', stamp: marker('last-backup'), days: 2 },
		{ label: 'Mac copy', stamp: marker('last-copy'), days: 14 }
	] };
}

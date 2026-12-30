import { readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { anything, exactly, integer, list, nullable, number, object, optional, text } from '../shape.js';

const reading = optional(nullable(number), null);
/** The node can leave its name and its sensor values out. Then the app knows only the services. */
const status = object({
	schema: exactly(1), generated: integer, failed_units: list(anything),
	services: list(object({ name: text, state: text })),
	node: optional(text, ''),
	cpu: optional(nullable(object({ temp_c: reading, load1: reading })), null),
	memory: optional(nullable(object({ used_mb: reading, total_mb: reading })), null)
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
			services: source.services.filter(({ name }) => name.startsWith('sjel-')),
			machine: source.node ? {
				name: source.node,
				temperature: source.cpu?.temp_c ?? null,
				load: source.cpu?.load1 ?? null,
				memory: source.memory?.used_mb != null && source.memory.total_mb
					? { used: source.memory.used_mb, total: source.memory.total_mb } : null
			} : null
		};
	} catch { /* No report does not mean all services are up. */ }
	return { report, backups: [
		{ label: 'USB backup', stamp: marker('last-backup'), days: 2 },
		{ label: 'Mac copy', stamp: marker('last-copy'), days: 14 }
	] };
}

#!/usr/bin/env node
/**
 * Turns the local catalog and its slides into a generated manifest and gated Worker media.
 * Copies no source media into static/. Without an external catalog, build synthetic fixtures.
 *
 * Needs LibreOffice, poppler and cwebp:  brew install --cask libreoffice && brew install poppler webp
 */

import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, copyFile, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { promisify } from 'node:util';

const run = promisify(execFile);

const APP = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const FIXTURES = join(APP, 'fixtures');
/**
 * Media never goes into `static/`: everything there is served by the adapter before any hook runs,
 * so the password could not gate it. `scripts/copy-media.mjs` moves this tree into the Worker's
 * assets directory after `vite build`, where `/media/*` is listed in `run_worker_first`.
 */
const OUT = join(APP, '.media/decks');
const WORK = join(APP, '.deck-build');
const STATE = join(WORK, 'state.json');
const GENERATED = join(APP, 'src/lib/generated/decks.json');

/** Wide edge of a rendered slide. A 16:9 projector gets 1080p, a phone gets a readable crop. */
const SLIDE_WIDTH = 1920;
/** Cover art on the library index: one row of cards is never wider than this. */
const THUMB_WIDTH = 640;
const WEBP_QUALITY = 82;
const CONCURRENCY = 4;

const args = process.argv.slice(2);
const production = args.includes('--production');
const force = args.includes('--force');
let decksDir;

const pad = (n) => String(n).padStart(2, '0');

async function exists(path) {
	return stat(path).then(
		(s) => s.isFile() || s.isDirectory(),
		() => false
	);
}

async function sha256(path) {
	return createHash('sha256').update(await readFile(path)).digest('hex');
}

/**
 * LibreOffice reads fonts through fontconfig. Without a config of its own it does not pick up
 * /System/Library/Fonts, so "Helvetica Neue" fell back to a serif and half the library rendered in
 * the wrong typeface. Pointing FONTCONFIG_FILE at a file that includes the machine's own config
 * fixes the substitution without changing the decks.
 */
async function fontconfig() {
	const candidates = [
		'/opt/homebrew/etc/fonts/fonts.conf',
		'/usr/local/etc/fonts/fonts.conf',
		'/etc/fonts/fonts.conf'
	];
	const include = candidates.find((p) => existsSync(p));
	if (!include) return null;
	const file = join(WORK, 'fonts.conf');
	await mkdir(WORK, { recursive: true });
	await writeFile(
		file,
		`<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
	<include ignore_missing="yes">${include}</include>
</fontconfig>
`
	);
	return file;
}

async function need(command, hint) {
	try {
		await run('which', [command]);
	} catch {
		throw new Error(`${command} not found. ${hint}`);
	}
}

/** Run `fn` over `items`, at most `limit` at a time, keeping result order. */
async function pool(items, limit, fn) {
	const results = [];
	let next = 0;
	async function worker() {
		while (next < items.length) {
			const i = next++;
			results[i] = await fn(items[i], i);
		}
	}
	await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
	return results;
}

/** Page count and page width in points, straight from the PDF. */
async function pdfInfo(pdf) {
	const { stdout } = await run('pdfinfo', [pdf]);
	const pages = Number(/^Pages:\s+(\d+)/m.exec(stdout)?.[1] ?? 0);
	const size = /^Page size:\s+([\d.]+) x ([\d.]+)/m.exec(stdout);
	if (!pages || !size) throw new Error(`pdfinfo could not read ${pdf}`);
	return { pages, widthPt: Number(size[1]), heightPt: Number(size[2]) };
}

/**
 * One deck: PDF pages to webp slides, plus cover thumb and the downloadable files.
 * Returns the entry that goes into the generated manifest.
 */
async function buildDeck(deck, pdfBytes, pptxBytes) {
	const pdf = join(WORK, 'pdf', `${deck.slug}.pdf`);
	const pagesPng = join(WORK, 'png', deck.slug);
	const out = join(OUT, deck.slug);

	await rm(pagesPng, { recursive: true, force: true });
	await mkdir(pagesPng, { recursive: true });
	await mkdir(out, { recursive: true });

	await run('pdftoppm', [
		'-png',
		'-scale-to-x',
		String(SLIDE_WIDTH),
		'-scale-to-y',
		'-1',
		pdf,
		join(pagesPng, 'slide')
	]);

	const pngs = (await readdir(pagesPng)).filter((f) => f.endsWith('.png')).sort();
	if (!pngs.length) throw new Error(`${deck.slug}: pdftoppm produced no pages`);

	// A deck that lost slides must not keep the old, longer tail of images around.
	const keep = new Set(pngs.map((_, i) => `${pad(i + 1)}.webp`));
	keep.add('thumb.webp');
	keep.add('slides.pdf');
	keep.add('slides.pptx');
	for (const stale of await readdir(out)) if (!keep.has(stale)) await rm(join(out, stale), { force: true });

	await pool(pngs, CONCURRENCY, async (png, i) => {
		const name = `${pad(i + 1)}.webp`;
		await run('cwebp', ['-quiet', '-q', String(WEBP_QUALITY), join(pagesPng, png), '-o', join(out, name)]);
	});
	await run('cwebp', [
		'-quiet',
		'-q',
		String(WEBP_QUALITY),
		'-resize',
		String(THUMB_WIDTH),
		'0',
		join(pagesPng, pngs[0]),
		'-o',
		join(out, 'thumb.webp')
	]);

	const downloads = deck.downloads ?? ['pdf'];
	if (downloads.includes('pdf')) {
		await copyFile(pdf, join(out, 'slides.pdf'));
		pdfBytes = (await stat(join(out, 'slides.pdf'))).size;
	} else {
		await rm(join(out, 'slides.pdf'), { force: true });
		pdfBytes = null;
	}
	if (downloads.includes('pptx')) {
		await copyFile(join(decksDir, deck.file), join(out, 'slides.pptx'));
		pptxBytes = (await stat(join(out, 'slides.pptx'))).size;
	} else {
		await rm(join(out, 'slides.pptx'), { force: true });
		pptxBytes = null;
	}

	const info = await pdfInfo(pdf);
	const images = (
		await pool([...keep].filter((f) => f.endsWith('.webp')), CONCURRENCY, async (f) =>
			stat(join(out, f)).then((s) => s.size)
		)
	).reduce((a, b) => a + b, 0);

	return {
		slides: pngs.length,
		width: SLIDE_WIDTH,
		height: Math.round((SLIDE_WIDTH * info.heightPt) / info.widthPt),
		pdfBytes,
		pptxBytes,
		imageBytes: images
	};
}

function human(bytes) {
	if (bytes === null) return '–';
	if (bytes < 1024) return `${bytes} B`;
	if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(0)} kB`;
	return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

async function main() {
	const configured = process.env.KARAOKE_DECKS_DIR;
	if (configured && !isAbsolute(configured)) throw new Error('KARAOKE_DECKS_DIR must be an absolute path.');
	if (production && !configured) throw new Error('Deploy requires KARAOKE_DECKS_DIR pointing to the private deck library.');
	decksDir = await realpath(configured || FIXTURES);
	if (production) {
		const fromWorkspace = relative(await realpath(join(APP, '../..')), decksDir);
		if (fromWorkspace !== '..' && !fromWorkspace.startsWith(`..${sep}`)) {
			throw new Error('The production catalog must be outside the Gatherings workspace.');
		}
	}
	const catalog = JSON.parse(await readFile(join(decksDir, 'catalog.json'), 'utf8'));
	const allPublished = catalog.decks.filter((d) => d.visibility === 'listed' || d.visibility === 'unlisted');
	const slugs = new Set();
	for (const { slug, file } of allPublished) {
		if (typeof slug !== 'string' || !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug) || slugs.has(slug)) {
			throw new Error('Published deck slugs must be unique and use lowercase letters, digits and hyphens.');
		}
		if (typeof file !== 'string' || file !== basename(file) || !/\.(pptx|ppsx|fodp)$/i.test(file)) {
			throw new Error(`Invalid slide source filename for ${slug}.`);
		}
		slugs.add(slug);
	}
	const state = await readFile(STATE, 'utf8')
		.then(JSON.parse, () => ({}));

	// Local preview can tolerate unfinished entries; a release must include every published deck.
	const notYet = [];
	for (const deck of allPublished) {
		const source = await stat(join(decksDir, deck.file)).catch(() => null);
		if (!source?.isFile()) notYet.push(deck);
	}
	const published = allPublished.filter((deck) => !notYet.includes(deck));
	if (production && (!published.length || notYet.length)) {
		throw new Error(`Production catalog is empty or incomplete (${notYet.length} missing slide sources).`);
	}

	await mkdir(OUT, { recursive: true });
	const active = new Set(published.map(({ slug }) => slug));
	for (const stale of await readdir(OUT)) {
		if (!active.has(stale)) await rm(join(OUT, stale), { recursive: true, force: true });
	}
	for (const stale of Object.keys(state)) if (!active.has(stale)) delete state[stale];

	const hashes = new Map();
	for (const deck of published) {
		hashes.set(deck.slug, `${await sha256(join(decksDir, deck.file))}:${JSON.stringify(deck.downloads ?? ['pdf'])}`);
	}

	const changed = [];
	for (const deck of published) {
		const built = await exists(join(OUT, deck.slug, 'thumb.webp'));
		if (force || !built || state[deck.slug]?.hash !== hashes.get(deck.slug)) changed.push(deck);
	}

	if (changed.length) {
		await need('soffice', 'brew install --cask libreoffice');
		await need('pdftoppm', 'brew install poppler');
		await need('pdfinfo', 'brew install poppler');
		await need('cwebp', 'brew install webp');
		await mkdir(join(WORK, 'pdf'), { recursive: true });
		const fonts = await fontconfig();
		console.log(`Converting ${changed.length} deck(s) to PDF…`);
		// One LibreOffice process per batch, with isolated profile and PDF output.
		const scratch = await mkdtemp(join(tmpdir(), 'karaoke-convert-'));
		try {
			await run('soffice', [
				'--headless', '--norestore', `-env:UserInstallation=${pathToFileURL(join(scratch, 'profile')).href}`,
				'--convert-to', 'pdf', '--outdir', scratch,
				...new Set(changed.map((deck) => join(decksDir, deck.file)))
			], { maxBuffer: 8 * 1024 * 1024, env: fonts ? { ...process.env, FONTCONFIG_FILE: fonts } : process.env });
			for (const deck of changed) {
				const produced = join(scratch, deck.file.replace(/\.[^.]+$/, '.pdf'));
				if (!(await exists(produced))) throw new Error(`soffice produced no PDF for ${deck.file}`);
				await copyFile(produced, join(WORK, 'pdf', `${deck.slug}.pdf`));
			}
		} finally {
			await rm(scratch, { recursive: true, force: true });
		}
	}

	for (const deck of changed) {
		process.stdout.write(`  ${deck.slug} … `);
		const entry = await buildDeck(deck, null, null);
		state[deck.slug] = { hash: hashes.get(deck.slug), ...entry };
		console.log(`${entry.slides} slides, ${human(entry.imageBytes)} of images`);
	}

	// The manifest holds only what was actually built, so a private deck cannot leak into the app.
	const decks = {};
	const totals = { slides: 0, images: 0, pdf: 0 };
	for (const deck of published) {
		const s = state[deck.slug];
		decks[deck.slug] = {
			slides: s.slides,
			width: s.width,
			height: s.height,
			pdfBytes: s.pdfBytes,
			pptxBytes: s.pptxBytes
		};
		totals.slides += s.slides;
		totals.images += s.imageBytes ?? 0;
		totals.pdf += s.pdfBytes ?? 0;
	}

	await mkdir(dirname(GENERATED), { recursive: true });
	await writeFile(
		GENERATED,
		JSON.stringify(
			{
				note: 'Generated by scripts/build-decks.mjs. Do not edit; run `npm run decks`.',
				categories: catalog.categories.map(({ id, label }) => ({ id, label })),
				catalog: published.map(({ slug, title, subtitle, category, visibility, year }) => ({
					slug, title, subtitle, category, visibility, year
				})),
				totals,
				decks
			},
			null,
			'\t'
		) + '\n'
	);
	await mkdir(WORK, { recursive: true });
	await writeFile(STATE, JSON.stringify(state, null, '\t') + '\n');

	console.log(
		`\n${published.length} published decks · ${totals.slides} slides · ${human(totals.images)} images · ${human(totals.pdf)} PDFs`
	);
	if (notYet.length)
		console.log(
			`⚠ ${notYet.length} deck(s) in catalog.json have no .pptx yet: ${notYet.map((d) => d.file).join(', ')}`
		);
	if (!changed.length) console.log('Nothing changed since the last build.');
}

main().catch((err) => {
	console.error(`\n✗ ${err.message}`);
	process.exit(1);
});

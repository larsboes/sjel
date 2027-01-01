import { execFileSync } from 'node:child_process';
import adapter from '@sveltejs/adapter-bun';
import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig } from 'vite';
import { MAX_IMPORT_BYTES } from './src/lib/server/limits.js';

/** The commit that `/healthz` reports. A build with uncommitted changes says so. */
function commit(): string {
	const git = (...args: string[]) =>
		execFileSync('git', args, { cwd: import.meta.dirname, encoding: 'utf8' }).trim();
	return git('rev-parse', 'HEAD') + (git('status', '--porcelain', '--', '.') ? '-dirty' : '');
}

export default defineConfig({
	plugins: [
		sveltekit({
			compilerOptions: { runes: true },
			adapter: adapter({
				precompress: true,
				serverOptions: { maxRequestBodySize: MAX_IMPORT_BYTES }
			}),
			version: { name: commit() },
			serviceWorker: { register: false },
			csp: {
				mode: 'nonce',
				directives: {
					'default-src': ['none'],
					'script-src': ['self'],
					'style-src': ['self'],
					'img-src': ['self'],
					'connect-src': ['self'],
					'manifest-src': ['self'],
					'form-action': ['self'],
					'frame-ancestors': ['none'],
					'base-uri': ['none']
				}
			}
		})
	],
	// Safari 26 and Chrome 140 know light-dark(). For older ones the build replaces it with variables of the root,
	// and then `.pane` cannot turn its own text light.
	build: { cssTarget: ['safari26', 'chrome140'] },
	server: { host: '127.0.0.1', port: 5180, strictPort: true }
});

export const THEME_KEY = 'theme';
const explicitThemes = ['light', 'dark'] as const;
type ExplicitTheme = (typeof explicitThemes)[number];
export type Theme = ExplicitTheme | 'system';

export function readTheme(value: string | undefined): Theme {
	return explicitThemes.find((theme) => theme === value) ?? 'system';
}

// app.html supplies the SvelteKit nonce. Run before paint, without a second request.
const bootstrap = `try {
	var savedTheme = localStorage.getItem(${JSON.stringify(THEME_KEY)});
	if (${JSON.stringify(explicitThemes)}.includes(savedTheme)) {
		document.documentElement.dataset.theme = savedTheme;
	}
} catch {}`;

export function injectThemeBootstrap({ html }: { html: string }): string {
	return html.replace('/* theme-bootstrap */', bootstrap);
}

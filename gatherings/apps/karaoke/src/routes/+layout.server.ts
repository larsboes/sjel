import type { LayoutServerLoad } from './$types';

/** The player is fullscreen chrome-free, so the layout needs to know before it renders. */
export const load: LayoutServerLoad = ({ url }) => ({
	immersive: url.pathname.startsWith('/play/'),
	title: 'PowerPoint Karaoke'
});

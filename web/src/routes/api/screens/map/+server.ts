import { screen } from '#lib/screens/screen.js';
import page from '#lib/screens/map.html?raw';

const map = screen(page);
export const GET = () => map.response();

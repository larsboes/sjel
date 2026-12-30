import { settle, type Body, type Pairs } from './layout.js';

self.addEventListener('message', ({ data }: MessageEvent<{ bodies: Body[]; pairs: Pairs; flat: boolean }>) => {
	const places = settle(data.bodies, data.pairs, data.flat);
	self.postMessage(places, { transfer: [places.buffer] });
});

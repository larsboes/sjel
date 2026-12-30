import { settle, type Body, type Pairs } from './layout.js';

self.addEventListener('message', ({ data }: MessageEvent<{ bodies: Body[]; pairs: Pairs }>) => {
	const places = settle(data.bodies, data.pairs);
	self.postMessage(places, { transfer: [places.buffer] });
});

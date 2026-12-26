import { getApp } from '#lib/server/app.js';
import { gearChoices } from '#lib/server/trips/gear.js';

export const GET = () => Response.json(gearChoices(getApp().db));

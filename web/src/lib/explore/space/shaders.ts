const SHARED = /* glsl */ `
precision highp float;
precision highp int;
precision highp sampler2D;
uniform mat4 viewMatrix;
uniform mat4 projectionMatrix;
uniform sampler2D uFrom, uTo, uLook, uState;
uniform float uGrow, uEase, uPixel, uDark, uCalm;
uniform vec2 uSize, uFog;
ivec2 cell(float i) { int n = int(i + 0.5); return ivec2(n % 64, n / 64); }
/** Its place, and its radius while it comes or goes. */
vec4 placeOf(ivec2 at) { return mix(texelFetch(uFrom, at, 0), texelFetch(uTo, at, 0), uGrow); }
/** How much of it is there, and its light: 0 recedes, 1 is plain, 2 leads. */
vec2 stateOf(ivec2 at) { vec4 s = texelFetch(uState, at, 0); return mix(s.xy, s.zw, uEase); }
float fogAt(float far) { return smoothstep(uFog.x, uFog.y, far); }
`;

export const NODE_VERTEX = /* glsl */ `${SHARED}
uniform float uChosen, uCursor;
in vec3 position;
in float aNode;
out vec2 vAt;
out vec3 vColour;
flat out vec4 vMark;
flat out vec3 vLight;
/** The bead ends at 1. The rest has room for rings and light. */
const float ROOM = 3.1;
void main() {
	ivec2 at = cell(aNode);
	vec4 place = placeOf(at);
	vec2 state = stateOf(at);
	vec4 look = texelFetch(uLook, at, 0);
	vec4 seen = viewMatrix * vec4(place.xyz, 1.0);
	float far = max(1.0, -seen.z);
	float lead = clamp(state.y - 1.0, 0.0, 1.0);
	float away = clamp(1.0 - state.y, 0.0, 1.0);
	float r = place.w * (1.0 - 0.3 * away + 0.12 * lead) * smoothstep(0.0, 1.0, state.x);
	// Close by, a bead stays a mark and does not become a planet.
	float seenR = r / (far * uPixel);
	r *= seenR > 11.0 ? (11.0 + (seenR - 11.0) * 0.4) / seenR : 1.0;
	r = max(r, mix(1.7, 3.2, lead) * far * uPixel * state.x);
	vAt = position.xy * ROOM;
	vColour = look.rgb;
	vMark = vec4(look.a, float(abs(aNode - uChosen) < 0.5), float(abs(aNode - uCursor) < 0.5), r / (far * uPixel));
	vLight = vec3(state.x, state.y, fogAt(far) * (1.0 - lead));
	seen.xy += position.xy * ROOM * r;
	gl_Position = projectionMatrix * seen;
	gl_Position.z = 0.0;
}`;

export const NODE_FRAGMENT = /* glsl */ `
precision highp float;
uniform float uDark;
uniform vec3 uAccent, uWarn, uDanger;
in vec2 vAt;
in vec3 vColour;
flat in vec4 vMark;
flat in vec3 vLight;
out vec4 colour;
/** Puts a layer with alpha over what is there. */
vec4 over(vec4 below, vec3 paint, float alpha) { return vec4(paint * alpha, alpha) + below * (1.0 - alpha); }
void main() {
	float d = length(vAt);
	float pixel = 1.0 / max(vMark.w, 0.5);
	float lead = clamp(vLight.y - 1.0, 0.0, 1.0);
	float away = clamp(1.0 - vLight.y, 0.0, 1.0);
	float fog = vLight.z;
	// What is far away is a little out of focus.
	float soft = pixel * 0.75 + fog * 0.28;
	float bead = 1.0 - smoothstep(1.0 - soft, 1.0 + soft * 0.35, d);

	// A ball of glass: a clear heart, a dense rim, light from the upper left and its reflection below.
	float z = sqrt(max(0.0, 1.0 - d * d));
	vec3 normal = vec3(vAt, z);
	float rim = pow(1.0 - z, 2.4);
	float sun = max(0.0, dot(normal, normalize(vec3(-0.5, 0.62, 0.6))));
	float glow = pow(max(0.0, dot(normal, normalize(vec3(0.5, -0.65, 0.35)))), 3.0);
	vec3 deep = vColour * mix(0.92, 0.66, uDark);
	vec3 clear = mix(vColour, vec3(1.0), mix(0.34, 0.2, uDark));
	vec3 paint = mix(deep, clear, smoothstep(0.05, 0.95, sun));
	paint = mix(paint, mix(vColour, vec3(1.0), 0.45), glow * 0.55 + rim * mix(0.12, 0.4, uDark));
	float shine = smoothstep(0.52, 0.0, length(vAt - vec2(-0.32, 0.38)) / mix(1.0, 0.8, fog));
	paint = mix(paint, vec3(1.0), shine * shine * mix(0.78, 0.6, uDark) * (1.0 - fog * 0.7) * smoothstep(2.0, 5.0, vMark.w));
	float body = bead * mix(mix(0.8, 0.86, uDark), 1.0, rim) * (1.0 - 0.62 * fog);

	vec4 c = vec4(0.0);
	// Light around what leads, and a soft one around everything in the dark.
	float halo = exp(-max(0.0, d - 0.9) * 3.2) * (1.0 - smoothstep(1.7, 2.3, d));
	c = over(c, vColour, halo * (lead * mix(0.26, 0.4, uDark) + uDark * 0.1 * (1.0 - fog)) * (1.0 - away));
	c = over(c, paint, body);

	// A broken ring is a finding, a closed one with a mark is urgent. So nobody needs the colour.
	float wide = max(0.09, pixel * 0.7);
	// Around a small bead it needs some air to be a ring.
	float at = clamp(6.0 * pixel, 1.48, 2.1);
	float line = 1.0 - smoothstep(wide, wide + pixel * 1.1, abs(d - at));
	if (vMark.x > 1.5) {
		float badge = 1.0 - smoothstep(0.3 - pixel, 0.3 + pixel, length(vAt - vec2(at * 0.71)));
		c = over(c, uDanger, max(line, badge) * (1.0 - 0.45 * fog));
	} else if (vMark.x > 0.5) {
		float part = abs(fract(atan(vAt.y, vAt.x) * 0.95493) - 0.5);
		c = over(c, uWarn, line * smoothstep(0.14, 0.2, part) * (1.0 - 0.45 * fog));
	}
	float ring = 1.0 - smoothstep(wide, wide + pixel * 1.2, abs(d - (vMark.x > 0.5 ? at + 0.42 : 1.5)));
	c = over(c, uAccent, ring * max(vMark.y, vMark.z * step(0.5, fract(atan(vAt.y, vAt.x) * 2.5465))));
	c *= vLight.x * mix(1.0, mix(0.2, 0.16, uDark), away);
	if (c.a < 0.004) discard;
	colour = c;
}`;

export const EDGE_VERTEX = /* glsl */ `${SHARED}
in vec3 position;
in vec2 aEnds;
in vec3 aLine;
out vec4 vColour;
out float vSide;
out float vAlong;
flat out vec2 vWide;
void main() {
	ivec2 from = cell(aEnds.x), to = cell(aEnds.y);
	vec3 a = (viewMatrix * vec4(placeOf(from).xyz, 1.0)).xyz;
	vec3 b = (viewMatrix * vec4(placeOf(to).xyz, 1.0)).xyz;
	float there = min(stateOf(from).x, stateOf(to).x);
	float light = mix(aLine.y, aLine.z, uEase);
	float lead = clamp(light - 1.0, 0.0, 1.0);
	// The part behind the camera would come back on the wrong side.
	float near = -2.0;
	if (a.z > near && b.z > near) { gl_Position = vec4(2.0, 2.0, 0.0, 1.0); return; }
	if (a.z > near) a = mix(b, a, (near - b.z) / (a.z - b.z));
	if (b.z > near) b = mix(a, b, (near - a.z) / (b.z - a.z));
	vec4 p = projectionMatrix * vec4(a, 1.0), q = projectionMatrix * vec4(b, 1.0);
	vec2 s = p.xy / p.w * uSize * 0.5, t = q.xy / q.w * uSize * 0.5;
	vec2 way = t - s;
	float size = max(length(way), 0.001);
	float half_ = mix(0.5, 1.0, lead);
	float end = position.x * 0.5 + 0.5;
	vec2 at = mix(s, t, end) + vec2(-way.y, way.x) / size * position.y * (half_ + 1.0);
	float far = mix(-a.z, -b.z, end);
	float fog = fogAt(far) * (1.0 - lead);
	float world = distance(a, b);
	// Many long lines make a haze, so they are fainter than the short ones inside a group.
	float plain = uCalm * mix(0.55, 0.42, uDark) * mix(1.0, 0.2, smoothstep(24.0, 260.0, world)) * mix(1.0, 0.22, fog);
	float alpha = light < 1.0 ? mix(0.05 * uCalm * uCalm, plain, light) : mix(plain, 0.92, lead);
	vColour = vec4(texelFetch(uLook, end < 0.5 ? from : to, 0).rgb, alpha * there);
	vSide = position.y * (half_ + 1.0);
	vAlong = end * size;
	vWide = vec2(half_, aLine.x);
	gl_Position = vec4(at / (uSize * 0.5), 0.0, 1.0);
}`;

export const EDGE_FRAGMENT = /* glsl */ `
precision highp float;
in vec4 vColour;
in float vSide;
in float vAlong;
flat in vec2 vWide;
out vec4 colour;
void main() {
	float alpha = vColour.a * (1.0 - smoothstep(vWide.x - 0.35, vWide.x + 0.65, abs(vSide)));
	if (vWide.y > 0.5) alpha *= smoothstep(0.0, 0.12, abs(fract(vAlong / 9.0) - 0.5) - 0.17);
	if (alpha < 0.003) discard;
	colour = vec4(vColour.rgb * alpha, alpha);
}`;

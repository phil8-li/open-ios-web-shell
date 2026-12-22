// SPDX-License-Identifier: MIT
// Curved viewport edges refract a single passing highlight. No perpetual sweep.
export const horizon = `
precision highp float;
varying vec2 v_uv;
uniform vec2 u_resolution;
uniform float u_time, u_pitch, u_isDark;
uniform vec3 u_colorA, u_colorB, u_bg;
void main() {
  vec2 p = v_uv - 0.5;
  float edge = smoothstep(0.03,0.55,abs(p.x));
  float rail = (p.y + 0.56*p.x*p.x + 0.06*p.x) * u_resolution.y / (u_pitch*2.5);
  float lens = fract(rail);
  float rim = smoothstep(0.84,1.0,lens);
  float band = 0.32+0.38*lens+0.27*rim;
  float focus = p.x + 0.25*p.y + 0.065*lens - mix(-0.97,0.97,smoothstep(0.0,4.3,u_time));
  float ray = exp(-70.0*focus*focus);
  float arc = exp(-9.0*pow(abs(p.y+0.06+0.65*p.x*p.x),2.0));
  float density = (0.055 + edge*(0.19+0.38*arc))*band;
  vec3 tint = mix(u_colorA,u_colorB,0.3+0.35*lens);
  vec3 glass = mix(u_bg,tint,density);
  gl_FragColor = vec4(mix(glass,vec3(1.0),(0.08*rim+ray*0.24)*edge*(1.0-0.65*u_isDark)),1.0);
}`;

export const spotlight = `
precision highp float;
varying vec2 v_uv;
uniform vec2 u_resolution, u_pointer;
uniform float u_pitch, u_isDark;
uniform vec3 u_colorA, u_colorB, u_bg;
void main() {
  vec2 q = v_uv-u_pointer;
  q.x *= u_resolution.x/u_resolution.y;
  float glow = exp(-6.0*dot(q,q));
  float slope = min(0.39,0.45*u_resolution.x/u_resolution.y);
  float height = v_uv.y-slope*abs(v_uv.x-0.5)+0.045*glow;
  float bar = fract(height*u_resolution.y/(3.4*u_pitch));
  float lip = smoothstep(0.87,1.0,bar);
  float edge = exp(-80.0*abs(q.x+0.24*q.y+bar*0.022));
  vec3 tint = mix(u_colorB,u_colorA,bar*bar);
  vec3 glass = mix(u_bg,tint,(0.19+0.28*glow+0.11*lip)*(0.45+0.55*bar));
  gl_FragColor = vec4(mix(glass,vec3(1.0),(0.22*edge+0.14*lip)*glow*(1.0-0.6*u_isDark)),1.0);
}`;

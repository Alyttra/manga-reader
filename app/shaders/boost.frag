#version 460 core
// Faded-scan boost: levels stretch, optional saturation, then a gamma curve, all in one pass.
// With black 0, white 1, saturation 1 and gamma 1 it returns the picture unchanged.
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;    // set by the engine to the picture's size (must be first)
uniform float uBlack;  // 0..1
uniform float uWhite;  // 0..1
uniform float uGamma;  // >= 1
uniform float uSat;    // 1 = keep colour as is
uniform sampler2D uTexture;

out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  vec4 src = texture(uTexture, uv);
  float a = src.a;
  vec3 c = a > 0.0 ? src.rgb / a : src.rgb;
  c = clamp((c - vec3(uBlack)) / (uWhite - uBlack), 0.0, 1.0);
  float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
  c = clamp(vec3(l) + (c - vec3(l)) * uSat, 0.0, 1.0);
  c = pow(c, vec3(uGamma));
  fragColor = vec4(c * a, a);
}

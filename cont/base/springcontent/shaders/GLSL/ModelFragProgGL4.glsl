#version 430 core

layout(binding = 0) uniform sampler2D tex1;
layout(binding = 1) uniform sampler2D tex2;

#if (USE_SHADOWS == 1)
	layout(binding = 2) uniform sampler2DShadow shadowTex;
	layout(binding = 3) uniform sampler2D shadowColorTex;
#endif

layout(binding = 4) uniform samplerCube reflectTex;

layout(binding = 20) uniform sampler2D tex3; // normal.xy, roughness, metalness; 1x1 if the model has none
layout(binding = 21) uniform samplerCube reflectMipTex; // reflectTex, but with its mipmaps

layout(std140, binding = 1) uniform UniformParamsBuffer {
	vec3 rndVec3; //new every draw frame.
	uint renderCaps; //various render booleans

	vec4 timeInfo;     //gameFrame, drawSeconds, interpolated(unsynced)GameSeconds(synced), frameTimeOffset
	vec4 viewGeometry; //vsx, vsy, vpx, vpy
	vec4 mapSize;      //xz, xzPO2
	vec4 mapHeight;    //height minCur, maxCur, minInit, maxInit

	vec4 fogColor;  //fog color
	vec4 fogParams; //fog {start, end, 0.0, scale}

	vec4 sunDir;

	vec4 sunAmbientModel;
	vec4 sunAmbientMap;
	vec4 sunDiffuseModel;
	vec4 sunDiffuseMap;
	vec4 sunSpecularModel;
	vec4 sunSpecularMap;

	vec4 shadowDensity; // {ground, units, 0.0, 0.0}

	vec4 windInfo; // windx, windy, windz, windStrength
	vec2 mouseScreenPos; //x, y. Screen space.
	uint mouseStatus; // bits 0th to 32th: LMB, MMB, RMB, offscreen, mmbScroll, locked
	uint mouseUnused;
	vec4 mouseWorldPos; //x,y,z; w=0 -- offmap. Ignores water, doesn't ignore units/features under the mouse cursor

	vec4 teamColor[2048]; // [0..254] team colors, [255] reserved, [256..2047] custom palette
};

in Data {
	centroid vec4 uvCoord;
	vec4 teamCol;

	vec4 worldPos;
	vec3 worldNormal;
	vec3 worldTangent;
	vec3 worldBitangent;

	// main light vector(s)
	vec3 worldCameraDir;
	// shadowPosition
	vec4 shadowVertexPos;
	// Auxilary
	float fogFactor;
};

uniform int shadingMode = 0; //NORMAL_SHADING

uniform vec4 alphaCtrl = vec4(0.0, 0.0, 0.0, 1.0); //always pass
uniform vec4 colorMult = vec4(1.0);
uniform vec4 nanoColor = vec4(0.0);

bool AlphaDiscard(float a) {
	float alphaTestGT = float(a > alphaCtrl.x) * alphaCtrl.y;
	float alphaTestLT = float(a < alphaCtrl.x) * alphaCtrl.z;

	return ((alphaTestGT + alphaTestLT + alphaCtrl.w) == 0.0);
}

vec3 GetShadowMult(vec3 shadowCoord, float NdotL) {
	#if (USE_SHADOWS == 1)
		float sh = min(texture(shadowTex, shadowCoord).r, smoothstep(0.0, 0.35, NdotL));
		vec3 shColor = texture(shadowColorTex, shadowCoord.xy).rgb;
		return mix(1.0, sh, shadowDensity.y) * shColor;
	#else
		return vec3(1.0);
	#endif
}

#if (DEFERRED_MODE == 1)
	out vec4 fragColor[GBUFFER_ZVALTEX_IDX];
#else
	out vec4 fragColor;
#endif

#define NORM2SNORM(value) (value * 2.0 - 1.0)
#define SNORM2NORM(value) (value * 0.5 + 0.5)

// a pure power, so that encode(decode(a) * decode(b)) == a * b, as the shading without tex3 has it
#define TO_LINEAR(value) pow(max(value, vec3(0.0)), vec3(2.2))
#define FROM_LINEAR(value) pow(max(value, vec3(0.0)), vec3(1.0 / 2.2))

// MikkTSpace: the interpolated vectors must not be normalized
vec3 GetMappedNormal(vec2 texNormal) {
	vec3 n = vec3(NORM2SNORM(texNormal), 0.0);
	n.z = sqrt(max(1.0 - dot(n.xy, n.xy), 0.0));
	n = n.x * worldTangent + n.y * worldBitangent + n.z * worldNormal;
	return normalize(dot(n, n) > 0.0 ? n : worldNormal); // zero where the model has no tangents
}

// squared GGX alpha, widened by how much the normal varies over the pixel (Tokuyoshi & Kaplanyan 2019)
float GetFilteredAlpha2(float roughness, vec3 N) {
	float alpha = max(roughness * roughness, 0.005);
	vec3 dNdx = dFdx(N);
	vec3 dNdy = dFdy(N);
	float kernel = 2.0 * 0.15915494 * (dot(dNdx, dNdx) + dot(dNdy, dNdy));
	return min(alpha * alpha + min(kernel, 0.18), 1.0);
}

// takes and returns display colors, computes in linear light
vec3 ShadePBR(vec3 color, float metalness, float alpha2, vec3 N) {
	vec3 L = normalize(sunDir.xyz);
	vec3 V = normalize(worldCameraDir);
	vec3 H = normalize(L + V);

	float NdotL = clamp(dot(N, L), 0.0, 1.0);
	float NdotV = clamp(dot(N, V), 0.001, 1.0);
	float NdotH = clamp(dot(N, H), 0.0, 1.0);
	float VdotH = clamp(dot(V, H), 0.0, 1.0);

	vec3 baseColor = TO_LINEAR(color);
	vec3 F0 = mix(vec3(0.04), baseColor, metalness);

	// decoded as a sum: a fully lit surface is then as bright as without tex3, as is one facing away
	vec3 ambientLight = TO_LINEAR(sunAmbientModel.rgb);
	vec3 sunLight = TO_LINEAR(sunAmbientModel.rgb + sunDiffuseModel.rgb) - ambientLight;

	// GGX, height-correlated Smith, Schlick; times pi, since the engine's light colors leave it out of Lambert too
	float d = (NdotH * alpha2 - NdotH) * NdotH + 1.0;
	float vis = 0.5 / (NdotL * sqrt(NdotV * NdotV * (1.0 - alpha2) + alpha2) + NdotV * sqrt(NdotL * NdotL * (1.0 - alpha2) + alpha2));
	vec3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);
	vec3 specular = F * (alpha2 / (d * d) * vis);

	// the bias against shadow acne belongs to the surface the shadow map has seen, not to the mapped normal
	vec3 shadowMult = GetShadowMult(shadowVertexPos.xyz / shadowVertexPos.w, clamp(dot(normalize(worldNormal), L), 0.0, 1.0));

	vec3 diffuseColor = baseColor * (1.0 - metalness);
	vec3 result = diffuseColor * ambientLight;
	result += ((1.0 - F) * diffuseColor * sunLight + specular * TO_LINEAR(sunSpecularModel.rgb)) * (NdotL * shadowMult);

	// the mip whose texels are about as wide as the lobe; not the last one, it has a single color per cube face
	float topMip = log2(float(textureSize(reflectMipTex, 0).x));
	float mip = clamp(topMip - 0.4 + 0.5 * log2(alpha2), 0.0, max(topMip - 1.0, 0.0));
	vec3 reflColor = TO_LINEAR(textureLod(reflectMipTex, reflect(-V, N), mip).rgb);

	// the sky in the cube map is usually brighter than the map's ambient light, which would lift dark rough
	// surfaces to grey; the rougher, the more the reflection follows the ambient light instead
	const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);
	float roughness = sqrt(sqrt(alpha2));
	float envLuma = dot(TO_LINEAR(textureLod(reflectMipTex, N, topMip).rgb), LUMA);
	reflColor *= mix(1.0, min(dot(ambientLight, LUMA) / max(envLuma, 0.001), 1.0), roughness);

	// environment BRDF, analytic fit by Karis (2014)
	vec4 r = roughness * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
	float a004 = min(r.x * r.x, exp2(-9.28 * NdotV)) * r.x + r.y;
	vec2 envBRDF = vec2(-1.04, 1.04) * a004 + r.zw;
	result += reflColor * max(F0 * envBRDF.x + envBRDF.y, vec3(0.0));

	return FROM_LINEAR(result);
}

void main(void)
{
	vec4 texColor1 = texture(tex1, uvCoord.xy);
	vec4 texColor2 = texture(tex2, uvCoord.xy);
	vec4 texColor3 = texture(tex3, uvCoord.xy);

	bool hasTex3 = (textureSize(tex3, 0).x > 1);
	vec3 pixelNormal = worldNormal;
	float alpha2 = 1.0;

	// needs derivatives, hence before the discard
	if (hasTex3) {
		pixelNormal = GetMappedNormal(texColor3.xy);
		alpha2 = GetFilteredAlpha2(texColor3.b, pixelNormal);
	}

	float alpha = teamCol.a * float(texColor2.a >= 0.5);
	if (AlphaDiscard(alpha))
		discard;

	texColor1.rgb = mix(texColor1.rgb, teamCol.rgb, texColor1.a);
	vec3 finalColor = texColor1.rgb;

	if (shadingMode == 0 && hasTex3) {
		finalColor = ShadePBR(texColor1.rgb, texColor3.a, alpha2, pixelNormal);
		finalColor += texColor1.rgb * texColor2.r; // self-illum, adds as much as it does without tex3
	} else if (shadingMode == 0) { // NORMAL_SHADING
		vec3 L = normalize(sunDir.xyz);
		vec3 V = normalize(worldCameraDir);
		vec3 H = normalize(L + V); //half vector
		vec3 N = normalize(worldNormal);
		vec3 R = -reflect(V, N);

		vec3 reflColor = texture(reflectTex, R).rgb;

		float NdotL = clamp(dot(N, L), 0.0, 1.0);
		float HdotN = clamp(dot(N, H), 0.0, 1.0);

		vec3 shadowMult = GetShadowMult(shadowVertexPos.xyz / shadowVertexPos.w, NdotL);

		vec3 light = sunAmbientModel.rgb + (NdotL * sunDiffuseModel.rgb);

		// A general rule of thumb is to set Blinn-Phong exponent between 2 and 4 times the Phong shininess exponent.
		vec3 specular = sunSpecularModel.rgb * min(pow(HdotN, 2.5 * sunSpecularModel.a) + 0.3 * pow(HdotN, 2.0 * 3.0), 1.0);
		specular *= (texColor2.g * 4.0);

		// no highlights if in shadow; decrease light to ambient level
		specular *= shadowMult;

		light = mix(sunAmbientModel.rgb, light, shadowMult);
		light = mix(light, reflColor, texColor2.g); // reflection
		light += texColor2.rrr; // self-illum

		finalColor = finalColor * light + specular;
	}

	#if (DEFERRED_MODE == 1)
		vec4 diffColor = colorMult * vec4(mix(texColor1.rgb, nanoColor.rgb, nanoColor.a), alpha);
		fragColor[GBUFFER_NORMTEX_IDX] = vec4(SNORM2NORM(pixelNormal), 1.0);
		fragColor[GBUFFER_DIFFTEX_IDX] = diffColor;
		fragColor[GBUFFER_SPECTEX_IDX] = vec4(texColor2.rgb, alpha);
		fragColor[GBUFFER_EMITTEX_IDX] = vec4(0.0, 0.0, 0.0, 0.0);
		fragColor[GBUFFER_MISCTEX_IDX] = vec4(0.0, 0.0, 0.0, 0.0);
	#else
		fragColor.rgb = mix(finalColor.rgb, fogColor.rgb, (1.0 - fogFactor) * int(shadingMode == 0) );
		fragColor.rgb = mix(fragColor.rgb ,  nanoColor.rgb, nanoColor.a * int(shadingMode == 0));
		fragColor.a   = alpha;
		fragColor *= colorMult;
	#endif
}
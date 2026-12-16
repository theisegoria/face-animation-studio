#include <metal_stdlib>
using namespace metal;
struct Vertex { float3 position, normal, color; };
struct Surface { float4 position [[position]]; float3 normal, color; };

float3 rotateScene(float3 p, float4 camera) {
    float s = sin(camera.x), c = cos(camera.x);
    float3 q = float3(c*p.x+s*p.z, p.y, -s*p.x+c*p.z);
    s = sin(camera.y); c = cos(camera.y);
    return float3(q.x, c*q.y-s*q.z, s*q.y+c*q.z);
}

vertex Surface sceneVertex(const device Vertex *vertices [[buffer(0)]], constant float4 &camera [[buffer(1)]],
                          uint index [[vertex_id]]) {
    Vertex in = vertices[index];
    float3 pos = rotateScene(in.position, camera);
    float scale = min(0.78f, 0.61f * camera.w) * camera.z;
    float w = 1.0f - 0.105f * pos.z;
    float4 clip = float4(pos.x * scale / camera.w, pos.y * scale, 0.5f - 0.18f*pos.z, w);
    return { clip, rotateScene(in.normal, camera), in.color };
}

fragment float4 sceneFragment(Surface in [[stage_in]]) {
    float3 n = normalize(in.normal);
    if (n.z < 0) n = -n;
    float3 l = normalize(float3(-0.4, 0.75, 0.55));
    float diffuse = 0.48f + 0.54f * saturate(dot(n,l));
    float spec = 0.11f * pow(saturate(dot(n, normalize(l + float3(0,0,1)))), 30.0f);
    return float4(max(in.color,0.0f) * diffuse + spec,1);
}

// The untextured procedural mask and vertex-painted rigs above retain their
// original shading. Imported glTF surface maps use a separate vertex stream.
struct PortraitVertex {
    float4 position [[position]];
    float3 point, normal, tint;
    float2 uv;
};
struct PortraitMaterial {
    float4 factor;
    float4 options; // tangent normal, roughness map, cornea, translucent
};

vertex PortraitVertex portraitVertex(const device Vertex *vertices [[buffer(0)]],
                                     constant float4 &camera [[buffer(1)]],
                                     const device float2 *uv [[buffer(2)]],
                                     uint id [[vertex_id]]) {
    Vertex v = vertices[id];
    float3 p = rotateScene(v.position, camera);
    float scale = min(0.78f, 0.61f * camera.w) * camera.z;
    float4 clip = float4(p.x * scale / camera.w, p.y * scale, 0.5f - 0.18f * p.z, 1.f - 0.105f * p.z);
    return {clip, p, rotateScene(v.normal, camera), v.color, uv[id]};
}

// Compute the tangent frame after deformation, including mirrored UV islands.
float3 detailNormal(float3 n, float3 dpdx, float3 dpdy, float2 dx, float2 dy, float3 detail) {
    float det = dx.x * dy.y - dx.y * dy.x;
    float3 t = (dpdx * dy.y - dpdy * dx.y) * sign(det);
    float3 b = (dpdy * dx.x - dpdx * dy.x) * sign(det);
    t -= n * dot(n,t);
    if (abs(det) < 1e-14f || dot(t,t) < 1e-20f) return n;
    t = normalize(t);
    b = cross(n,t) * (dot(cross(n,t),b) < 0.f ? -1.f : 1.f);
    float3 bumped = t * detail.x + b * detail.y + n * detail.z;
    return dot(bumped,bumped) > 1e-8f ? normalize(bumped) : n;
}

fragment float4 portraitFragment(PortraitVertex in [[stage_in]],
                                  constant PortraitMaterial &mat [[buffer(0)]],
                                  texture2d<float> baseMap [[texture(0)]],
                                  texture2d<float> normalMap [[texture(1)]],
                                  texture2d<float> roughnessMap [[texture(2)]]) {
    constexpr sampler s(address::repeat, filter::linear, mip_filter::linear);
    float4 pigment = baseMap.sample(s, in.uv) * mat.factor;
    float3 n = normalize(in.normal);
    float3 view = normalize(float3(0,0,9.524) - in.point);
    if (dot(n,view) < 0) n = -n;
    if (mat.options.x > 0.5f) {
        n = detailNormal(n, dfdx(in.point), dfdy(in.point), dfdx(in.uv), dfdy(in.uv),
                         normalMap.sample(s,in.uv).xyz * 2.f - 1.f);
    }
    float rough = mat.options.y > 0.5f ? clamp(roughnessMap.sample(s, in.uv).g, 0.18f, 1.f) : 0.57f;
    float3 key = normalize(float3(-0.5,0.62,0.76));
    float3 fill = normalize(float3(0.7,0.28,0.4));
    float nh = saturate(dot(n, normalize(view + key)));
    if (mat.options.z > 0.5f) {
        // Clear outer surface. Preserve the iris below the catchlights.
        float glint = pow(nh, 540.f) + 0.36f * pow(saturate(dot(n, normalize(view + fill))), 780.f);
        float reflection = 0.017f + 0.22f * pow(1.f - saturate(dot(n,view)), 5.f);
        return float4(1.f, 1.f, 1.f, saturate(reflection + glint));
    }
    float diffuse = saturate((dot(n,key) + 0.26f) / 1.26f);
    float3 lighting = 0.24f + float3(0.96,0.915,0.87)*diffuse
                       + float3(0.22,0.255,0.31)*saturate(dot(n,fill));
    float3 albedo = pigment.rgb * in.tint;
    float highlight = 0.026f * (1.1f-rough) * pow(nh, mix(160.f, 12.f, rough));
    float3 rgb = albedo * lighting + highlight;
    return float4(rgb, mat.options.w > 0.5f ? pigment.a : 1.f);
}

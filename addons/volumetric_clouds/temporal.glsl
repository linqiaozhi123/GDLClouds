#[compute]
#version 450
#include "res://addons/volumetric_clouds/common.glslinc"
layout(set=0,binding=4) uniform sampler2D current;
layout(set=0,binding=5) uniform sampler2D distances;
layout(set=0,binding=6) uniform sampler2D history;
layout(set=0,binding=7,rgba16f) uniform restrict writeonly image2D resolved;

void main() {
    ivec2 id=ivec2(gl_GlobalInvocationID.xy);
    ivec2 size=imageSize(resolved);
    if (any(greaterThanEqual(id,size))) return;
    vec2 uv=(vec2(id)+.5)/vec2(size);
    vec4 c=texelFetch(current,id,0);
    vec3 depth=texelFetch(distances,id,0).rgb;
    vec3 p=CAM-f.last_origin.xyz+ray(uv)*depth.r;
    // Previous origin already contains the low layer's wind displacement.
    p.xz-=f.windStep.xy*(depth.b-1.);
    float z=dot(p,f.last_front.xyz);
    vec2 ndc=vec2(dot(p,f.last_right.xyz),-dot(p,f.last_up.xyz))
             / (max(z,1e-5)*vec2(f.last_right.w,f.last_up.w));
    if (z>0. && all(lessThan(abs(ndc),vec2(.9999))) && f.last_origin.w>0.) {
        vec4 previous=textureLod(history,ndc*.5+.5,0.);
        vec4 old=previous;
        vec4 m=vec4(0.),v=vec4(0.);
        vec4 filtered=vec4(0.);
        vec2 gradient=vec2(0.);
        for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++) {
            vec4 n=texelFetch(current,clamp(id+ivec2(x,y),ivec2(0),size-1),0);
            m+=n;
            v+=n*n;
            gradient+=vec2(x,y)*(luminance(n.rgb)-.5*n.a);
            filtered+=n*((x==0 ? 2. : 1.)*(y==0 ? 2. : 1.)/16.);
        }
        m/=9.;
        vec4 sigma=sqrt(max(v/9.-m*m,vec4(0.)));
        vec4 extent=1.45*sigma+.006;
        old=clamp(old,min(c,m-extent),max(c,m+extent));
        // Smooth subpixel changes in the light integral without blurring
        // strong silhouette breaks or the full-resolution sky.
        // A coherent edge has a large fitted slope relative to its variance.
        // Interleaved march noise has a large variance but very little slope.
        float spread=luminance(sigma.rgb)+.5*sigma.w;
        float edge=smoothstep(.48,1.12,length(gradient)/(6.*spread+.026));
        float blend=f.acShape.x>=6. ? mix(.36,.06,edge) : mix(.89,.14,edge);
        c=mix(c,filtered,blend);
        // Opacity alone cannot detect a moving shadow inside an opaque bank.
        // Admit stochastic variation, reject light changes outside local noise.
        float lightDiff=abs(luminance(c.rgb-old.rgb))-.65*luminance(sigma.rgb);
        float diff=max(abs(c.a-old.a)-.65*sigma.w,lightDiff/(.40+luminance(m.rgb)));
        float confidence=f.last_origin.w*(1.-.65*smoothstep(.14,.58,diff));
        c=mix(c,old,confidence);
        // Limit changes on provisional frames. Only the completed cycle
        // is fed back into the next cycle.
        if (f.resolve.w==1.) c=mix(previous,c,.5);
        if (f.resolve.w<0.) c=mix(previous,c,-f.resolve.w*.125);
    }
    imageStore(resolved,id,c);
}

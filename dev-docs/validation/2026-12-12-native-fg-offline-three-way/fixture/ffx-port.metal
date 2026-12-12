// FidelityFX Optical Flow 1.1.2 (SDK v1.1.4) core search/filter/scale Metal port.
// Copyright (C) 2024 Advanced Micro Devices, Inc.
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
// of the Software, and to permit persons to whom the Software is furnished to do
// so, subject to the following conditions: The above copyright notice and this
// permission notice shall be included in all copies or substantial portions of
// the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
// EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
// IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
// DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
// ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
// DEALINGS IN THE SOFTWARE.

kernel void probe_convert(texture2d<float,access::sample> y [[texture(0)]],
    texture2d<float,access::sample> uv [[texture(1)]], texture2d<float,access::write> dst [[texture(2)]],
    constant FgUniform &u [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    if(any(p>=u.srcSize))return;
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    dst.write(float4(sampleNv12RgbFg(y,uv,s,(float2(p)+.5)/float2(u.srcSize),u),1),p);
}
kernel void probe_finish(texture2d<float,access::read> src [[texture(0)]],
    texture2d<float,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x<dst.get_width()&&p.y<dst.get_height())dst.write(src.read(p),p);
}
kernel void ffx_prepare(texture2d<float,access::read> rgb [[texture(0)]],
    texture2d<float,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width()||p.y>=dst.get_height())return;
    float q=floor(dot(rgb.read(p).rgb,float3(.2126,.7152,.0722))*255.0);
    dst.write(float4(q/255.0,0,0,1),p);
}
inline uint ffx_luma(texture2d<float,access::read> t,int2 p) {
    int2 m=int2(t.get_width()-1,t.get_height()-1);
    return uint(round(t.read(uint2(clamp(p,int2(0),m))).r*255.0));
}
inline int2 ffx_vector(texture2d<float,access::read> t,int2 p) {
    int2 m=int2(t.get_width()-1,t.get_height()-1);
    return int2(t.read(uint2(clamp(p,int2(0),m))).rg);
}
kernel void ffx_down(texture2d<float,access::read> src [[texture(0)]],
    texture2d<float,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width()||p.y>=dst.get_height())return;
    int2 b=int2(p)*2;
    uint v=(ffx_luma(src,b)+ffx_luma(src,b+int2(1,0))+ffx_luma(src,b+int2(0,1))+ffx_luma(src,b+1))/4;
    dst.write(float4(float(v)/255.0,0,0,1),p);
}
// 64 lanes cooperate on one 8x8 block; four adjacent candidate offsets per lane.
// Scalar/vector SAD preserves the 256 offsets and masks zero reference luma.
kernel void ffx_search(texture2d<float,access::read> first [[texture(0)]],
    texture2d<float,access::read> second [[texture(1)]],texture2d<float,access::read> prediction [[texture(2)]],
    texture2d<float,access::write> output [[texture(3)]],constant uint &flags [[buffer(0)]],
    uint2 block [[threadgroup_position_in_grid]],uint tid [[thread_index_in_threadgroup]]) {
    threadgroup uchar ref[64];threadgroup uchar area[576];threadgroup uint best[64];
    int2 base=int2(block)*8;
    int2 mv=(flags&1)?int2(0):ffx_vector(prediction,int2(block));
    ref[tid]=uchar(ffx_luma(first,base+int2(tid%8,tid/8)));
    for(uint i=tid;i<576;i+=64)area[i]=uchar(ffx_luma(second,base+mv-8+int2(i%24,i/24)));
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint x=(tid%4)*4,y=tid/4;
    uint4 sums=uint4(0);
    for(uint by=0;by<8;by++)for(uint bx=0;bx<8;bx++){
        uint r=ref[by*8+bx];
        uint at=(y+by)*24+x+bx;
        uint4 vals=uint4(area[at],area[at+1],area[at+2],area[at+3]);
        sums+=r?uint4(abs(int4(vals)-int4(r))):uint4(0);
    }
    uint key=0xffffffffu;
    for(uint k=0;k<4;k++){
        uint cx=x+k;
        uint tie=uint(abs(int(y)-8))<<12|uint(abs(int(cx)-8))<<8|y<<4|cx;
        key=min(key,(sums[k]<<16)|tie);
    }
    best[tid]=key;threadgroup_barrier(mem_flags::mem_threadgroup);
    for(uint step=32;step;step>>=1){if(tid<step)best[tid]=min(best[tid],best[tid+step]);threadgroup_barrier(mem_flags::mem_threadgroup);}
    if(tid==0){
        int2 delta=int2(int(best[0]&15)-8,int((best[0]>>4)&15)-8);
        int2 result=mv+delta;
        // FFX_LOCAL_SEARCH_FALLBACK: zero candidate wins tied cost at level zero.
        uint zeroSad=0;
        for(uint i=0;i<64;i++){uint r=ref[i];if(r)zeroSad+=uint(abs(int(r)-int(ffx_luma(second,base+int2(i%8,i/8)))));}
        if((flags&2)&&zeroSad<=(best[0]>>16))result=int2(0);
        output.write(float4(float2(result),0,0),block);
    }
}
kernel void ffx_filter(texture2d<float,access::read> src [[texture(0)]],
    texture2d<float,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width()||p.y>=dst.get_height())return;
    int2 values[9];int n=0;
    for(int x=-1;x<=1;x++)for(int y=-1;y<=1;y++)values[n++]=ffx_vector(src,int2(p)+int2(x,y));
    uint key=0xffffffffu;
    for(uint i=0;i<9;i++){uint sum=0;for(uint j=0;j<9;j++){int2 d=values[i]-values[j];sum+=uint(d.x*d.x+d.y*d.y);}key=min(key,(sum<<4)|i);}
    dst.write(float4(float2(values[key&15]),0,0),p);
}
kernel void ffx_scale(texture2d<float,access::read> first [[texture(0)]],
    texture2d<float,access::read> second [[texture(1)]],texture2d<float,access::read> src [[texture(2)]],
    texture2d<float,access::write> dst [[texture(3)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x>=dst.get_width()||p.y>=dst.get_height())return;
    uint bestSad=0xffffffffu;int2 mv=0;
    for(int k=0;k<4;k++){
        int2 candidate=ffx_vector(src,int2(p/2)+int2(k%2-1+int(p.x%2),k/2-1+int(p.y%2)));
        uint sad=0;
        for(int y=0;y<4;y++)for(int x=0;x<4;x++){
            int2 q=int2(p)*4+int2(x,y);uint a=ffx_luma(first,q);
            if(a)sad+=uint(abs(int(a)-int(ffx_luma(second,q+candidate))));
        }
        if(sad<bestSad){bestSad=sad;mv=candidate;}
    }
    dst.write(float4(float2(mv*2),0,0),p);
}

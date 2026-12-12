// Drafts use parallel linear-light and OKLab math. Final frames and files
// always run the shared C++ implementation so driver rounding cannot leak in.
const shader = `
@group(0) @binding(0) var<storage, read> src: array<u32>;
@group(0) @binding(1) var<storage, read_write> dst: array<u32>;
@group(0) @binding(2) var<storage, read> p: array<f32>;
fn clamp01(x:f32)->f32{return clamp(x,0.,1.);}
fn lab(c:vec3f)->vec3f{
 let v=pow(vec3f(dot(c,vec3f(.41222147,.53633254,.05144599)),dot(c,vec3f(.21190350,.68069955,.10739696)),dot(c,vec3f(.08830246,.28171884,.62997870))),vec3f(1./3.));
 return vec3f(dot(v,vec3f(.21045426,.79361779,-.00407205)),dot(v,vec3f(1.9779985,-2.4285922,.4505937)),dot(v,vec3f(.02590404,.78277177,-.80867577)));
}
fn rgb(t:vec3f)->vec3f{
 let u=t.x+vec3f(.39633778,-.10556135,-.08948418)*t.y+vec3f(.21580376,-.06385417,-1.29148555)*t.z;
 let v=u*u*u;
 return clamp(vec3f(dot(v,vec3f(4.07674166,-3.30771159,.23096993)),dot(v,vec3f(-1.268438,2.6097574,-.3413194)),dot(v,vec3f(-.00419609,-.70341861,1.7076147))),vec3f(0),vec3f(1));
}
fn sector(start:u32,pos:f32)->f32{
 let i=u32(pos)%12u;
 return mix(p[start+i],p[start+(i+1u)%12u],fract(pos));
}
@compute @workgroup_size(128)
fn edit(@builtin(global_invocation_id) id:vec3u){
 let i=id.x;
 if(i>=arrayLength(&src)){return;}
 let v=unpack4x8unorm(src[i]).rgb;
 var c=select(pow((v+.055)/1.055,vec3f(2.4)),v/12.92,v<=vec3f(.04045))*p[0]*vec3f(p[1],p[2],p[3]);
 let l=dot(c,vec3f(.2126,.7152,.0722));
 let x=clamp01(l);
 let light=l*exp2(p[4]*pow(1.-x,3.)+p[5]*x*x+p[9]*pow(x,4.)+p[10]*pow(1.-x,8.));
 let gain=.18*pow(max(light/.18,1e-7),p[6])/max(l,1e-7);
 c=clamp(c*gain,vec3f(0),vec3f(1));
 if(p[7]!=0||p[8]!=0){
   let t=lab(c);let k=length(t.yz);
   c=rgb(vec3f(t.x,t.yz*(1.+clamp01(k/.018)*(p[7]+p[8]*clamp01(1.-k/.2)))));
 }
 if(p[11]!=0){
   let t=lab(c);let k=length(t.yz);
   if(k>1e-6){
     let a=atan2(t.z,t.y);
     let pos=fract(a/6.2831853)*12.;
     let gate=clamp01(k/.035);
     let b=a+gate*radians(sector(36u,pos));
     let chroma=k*max(0.,1.+gate*sector(12u,pos));
     c=rgb(vec3f(clamp01(t.x+gate*sector(24u,pos)),chroma*vec2f(cos(b),sin(b))));
   }
 }
 let result=select(1.055*pow(c,vec3f(1./2.4))-.055,c*12.92,c<=vec3f(.0031308));
 dst[i]=pack4x8unorm(vec4f(result,1));
}`;
let state;
async function create() {
  const adapter = await navigator.gpu?.requestAdapter();
  if (!adapter) return null;
  const device = await adapter.requestDevice();
  const pipeline = await device.createComputePipelineAsync({
    layout: "auto",
    compute: {
      module: device.createShaderModule({ code: shader }),
      entryPoint: "edit",
    },
  });
  device.lost.then(() => {
    state = null;
  });
  return { device, pipeline };
}
export async function compute(pixels, params) {
  try {
    if (state === undefined) state = await create();
    if (!state) return false;
    const { device, pipeline } = state,
      n = pixels.byteLength,
      U = GPUBufferUsage;
    if (state.n !== n) {
      state.buffers?.forEach((b) => b.destroy());
      const buffer = (size, usage) => device.createBuffer({ size, usage });
      const buffers = [
        buffer(n, U.STORAGE | U.COPY_DST),
        buffer(n, U.STORAGE | U.COPY_SRC),
        buffer(params.byteLength, U.STORAGE | U.COPY_DST),
        buffer(n, U.COPY_DST | U.MAP_READ),
      ];
      state.group = device.createBindGroup({
        layout: pipeline.getBindGroupLayout(0),
        entries: buffers
          .slice(0, 3)
          .map((buffer, binding) => ({ binding, resource: { buffer } })),
      });
      state.buffers = buffers;
      state.n = n;
    }
    const [input, output, settings, read] = state.buffers;
    device.queue.writeBuffer(input, 0, pixels);
    device.queue.writeBuffer(settings, 0, params);
    const encoder = device.createCommandEncoder(),
      pass = encoder.beginComputePass();
    pass.setPipeline(pipeline);
    pass.setBindGroup(0, state.group);
    pass.dispatchWorkgroups(Math.ceil(n / 512));
    pass.end();
    encoder.copyBufferToBuffer(output, 0, read, 0, n);
    device.queue.submit([encoder.finish()]);
    await read.mapAsync(GPUMapMode.READ);
    pixels.set(new Uint8Array(read.getMappedRange()));
    read.unmap();
    return true;
  } catch (error) {
    console.warn("WebGPU unavailable, using WebAssembly", error);
    state = null;
    return false;
  }
}

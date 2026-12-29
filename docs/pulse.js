"use strict";
const fragment = `#version 300 es
precision highp float;
precision highp sampler3D;
uniform sampler3D prevField;
uniform sampler3D nextField;
uniform float blend;
uniform float pitch;
uniform vec4 args;
uniform bool showCuts;
out vec4 frag;
float saturate(float x) {return clamp(x,0.,1.);}
vec3 saturate(vec3 x) {return clamp(x,vec3(0.),vec3(1.));}
const vec3 fabBox=vec3(1.5,1.,1.);
const vec3 fabLight=vec3(-.447214,.8,.4);
vec2 fabBounds(vec3 o,vec3 d) {
    vec3 l=(-fabBox-o)/d,h=(fabBox-o)/d;
    vec3 a=min(l,h),b=max(l,h);
    return vec2(max(max(a.x,a.y),max(0.,a.z)),min(min(b.x,b.y),b.z));
}
float fabP(vec3 p) {
    vec3 uv=p.zyx*vec3(.5,.5,1./3.)+vec3(.064,.889,.5);
    vec2 q=(255.*vec2(textureLod(prevField,uv,0.).r,textureLod(nextField,uv,0.).r)-128.)/36.;
    return mix(sinh(q.x),sinh(q.y),blend)*.25;
}
vec3 fabMist(float s) {
    return mix(vec3(.10,.24,1.),mix(vec3(.005,.74,.89),vec3(1.25,.26,.012),
        smoothstep(.21,.86,s)),smoothstep(-.035,.085,s));
}
vec3 fabNormal(vec3 p) {
    vec3 e=vec3(.038,0.,0.);
    return normalize(vec3(fabP(p-e)-fabP(p+e),
        fabP(p-e.yxz)-fabP(p+e.yxz),fabP(p-e.yzx)-fabP(p+e.yzx))+1.e-7);
}
// A finite optical depth toward the key light. Only the optical transfer function is illustrative.
float fabShadow(vec3 p) {
    vec2 span=fabBounds(p,fabLight);
    float dt=(span.y-span.x)/12.;
    if (dt<=0.) return 1.;
    float a=0.;
    for (int i=0;i<12;i++) a+=abs(fabP(p+fabLight*(span.x+(float(i)+.5)*dt)));
    return exp(-2.4*a*dt);
}
vec3 fabTrace(vec3 o,vec3 d,vec3 background,int count) {
    vec2 span=fabBounds(o,d);
    if(span.x>=span.y) return background;
    float dt=(span.y-span.x)/float(count);
    vec3 sum=vec3(0.);
    float trans=1.;
    float prev=0.;
    bool hit=false;
    for(int i=0;i<count;i++) {
        vec3 p=o+d*(span.x+(float(i)+.5)*dt);
        float s=fabP(p);
        float x=abs(s);
        vec3 col=fabMist(s);
        float alpha=1.-exp(-dt*max(0.,x-.108)*3.9);
        if(i>0 && !hit && x>=.255 && prev<.255){
            hit=true;
            vec3 at=p-d*(dt*saturate((x-.255)/max(.00001,x-prev)));
            vec3 n=fabNormal(at)*sign(s);
            float f=pow(1.-saturate(dot(-d,n)),3.);
            float gloss=pow(saturate(dot(reflect(d,n),fabLight)),36.);
            float lit=saturate(dot(n,fabLight))*.72+.24;
            float sh=fabShadow(at+n*.02);
            sum+=trans*(.18*lit*col*(.22+sh)+(.44*f+1.18*gloss*sh)*mix(col,vec3(.68,.94,1.),.58));
            trans*=.9;
        }
        float shell=exp(-abs(x-.19)*94.)*.52+exp(-abs(x-.43)*85.)*.62;
        sum+=trans*col*(alpha*(.29+.79*min(x,1.24))+shell*dt);
        trans*=1.-alpha;
        prev=x;
        if(trans<.012) break;
    }
    return sum+trans*background;
}
void main() {
    vec2 q=vec2(gl_FragCoord.x,args.y-gl_FragCoord.y);
    vec2 uv=(q.xy-.5*args.xy)/args.y;
    float yaw=args.z;
    vec3 eye=vec3(4.92*sin(yaw),pitch,4.92*cos(yaw));
    vec3 f=normalize(vec3(0,-.265,0)-eye);
    vec3 r=normalize(cross(f,vec3(0,1,0)));
    vec3 d=normalize(f*1.535+r*uv.x-cross(r,f)*uv.y);
    vec3 sky=vec3(.0008,.0017,.0054)+vec3(.0035,.0072,.016)*exp(-abs(d.y+.14)*5.);
    vec3 bg=sky;
    if (d.y<-.001){
        vec3 p=eye+d*((-1.04-eye.y)/d.y);
        vec2 m=abs(p.xz)-vec2(1.5,1.);
        float edge=max(m.x,m.y);
        vec3 stage=vec3(.004,.012,.021);
        vec2 grid=abs(fract(p.xz*4.+.5)-.5);
        float wire=1.-smoothstep(.002,.013,min(grid.x,grid.y));
        stage+=vec3(.009,.024,.04)*wire;
        float cuts=abs(abs(p.x)-.5);
        if(showCuts) stage+=vec3(.95,.51,.19)*.48*exp(-cuts*174.)*step(abs(p.z),1.08);
        stage+=vec3(.24,.77,1.)*.65*exp(-abs(edge)*165.);
        if(edge<1. && args.w>0.) {
            stage*=.23+.77*fabShadow(p);
            vec3 bounce=fabTrace(p,reflect(d,vec3(0,1,0)),sky,32);
            stage+=bounce*(.39+.7*pow(1.+d.y,3.));
        }
        bg=mix(sky,stage,exp(-max(0.,edge)*2.));
    }
    vec3 color=fabTrace(eye,d,bg,80);
    vec2 span=fabBounds(eye,d);
    if (span.x<span.y) {
        vec3 a=abs(abs(eye+span.x*d)-fabBox);
        float dist=min(max(a.x,a.y),min(max(a.y,a.z),max(a.z,a.x)));
        color+=vec3(.028,.081,.112)*exp(-dist*200.);
    }
    color=1.-exp(-1.36*color);
    frag=vec4(pow(saturate(color),vec3(1./2.2)),1.);
}
`;
const $ = id => document.getElementById(id);
const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;
const video = $("video"), canvas = $("volume");
let zh = location.hash === "#zh" || navigator.language.startsWith("zh");
let started = false, loading = false, active = false, playing = !reduced, dirty = true;
let angle = 0, pitch = 1.74, position = 0, last = 0, finger;
const clamp = (v,lo,hi) => Math.min(hi,Math.max(lo,v));
function language() {
    document.documentElement.lang = zh ? "zh" : "en";
    for (const el of document.querySelectorAll("[data-zh]")) {
        el.dataset.en ??= el.textContent;
        el.textContent = zh ? el.dataset.zh : el.dataset.en;
    }
    $("lang").textContent = zh ? "EN" : "中文";
    $("play").textContent = playing ? (zh ? "暂停" : "Pause") : (zh ? "播放" : "Play");
    dirty = true;
}
$("lang").onclick = () => {zh = !zh; language();};
language();
if (!reduced) video.play().catch(()=>{});
function graphics() {
    const gl = canvas.getContext("webgl2", {alpha:false, antialias:false, depth:false});
    if (!gl) throw Error("WebGL 2");
    const program = gl.createProgram();
    for (const [kind,code] of [[gl.VERTEX_SHADER,`#version 300 es
    void main(){gl_Position=vec4(gl_VertexID==1?3.:-1.,gl_VertexID==2?3.:-1.,0.,1.);}`],[gl.FRAGMENT_SHADER,fragment]]) {
        const shader=gl.createShader(kind);
        gl.shaderSource(shader,code);
        gl.compileShader(shader);
        if (!gl.getShaderParameter(shader,gl.COMPILE_STATUS)) throw Error(gl.getShaderInfoLog(shader));
        gl.attachShader(program,shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program,gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);
    const u = name => gl.getUniformLocation(program,name);
    const keys = [-1,-1];
    for (let i=0;i<2;i++) {
        gl.activeTexture(gl.TEXTURE0+i);
        gl.bindTexture(gl.TEXTURE_3D,gl.createTexture());
        gl.texParameteri(gl.TEXTURE_3D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_3D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
        gl.texStorage3D(gl.TEXTURE_3D,1,gl.R8,48,48,72);
        gl.uniform1i(u(i ? "nextField":"prevField"),i);
    }
    function upload(slot,idx,bytes) {
        if (keys[slot] === idx) return;
        gl.activeTexture(gl.TEXTURE0+slot);
        gl.texSubImage3D(gl.TEXTURE_3D,0,0,0,0,48,48,72,gl.RED,gl.UNSIGNED_BYTE,bytes,idx*48*48*72);
        keys[slot]=idx;
    }
    return (step,frames,meta) => {
        const k=meta.steps;
        let j=1;
        while (j<k.length-1 && k[j]<step) j++;
        upload(0,j-1,frames);
        upload(1,j,frames);
        gl.uniform1f(u("blend"),(step-k[j-1])/(k[j]-k[j-1]));
        gl.uniform1f(u("pitch"),pitch);
        gl.uniform1i(u("showCuts"),$("cuts").checked?1:0);
        gl.uniform4f(u("args"),canvas.width,canvas.height,angle-.36+.63*(step-1)/600,$("mirror").checked?1:0);
        gl.drawArrays(gl.TRIANGLES,0,3);
    };
}
async function get(path) {
    if (window.localPulse && window.localPulse[path]) {
        return Uint8Array.from(atob(window.localPulse[path]),c=>c.charCodeAt(0));
    }
    const r=await fetch(path);
    if (!r.ok) throw Error(path);
    return new Uint8Array(await r.arrayBuffer());
}
async function hash(data) {
    const digest=await crypto.subtle.digest("SHA-256",data);
    return Array.from(new Uint8Array(digest),b=>b.toString(16).padStart(2,"0")).join("");
}
async function init() {
    const draw=graphics();
    const [raw,manifest,times]=await Promise.all(["data/pulse.bin","data/pulse.json","data/live-timed.csv"].map(get));
    const meta=JSON.parse(new TextDecoder().decode(manifest));
    if (raw.length!==meta.bytes || await hash(raw)!==meta.sha256) throw Error("Field signature");
    const stream=new Blob([raw]).stream().pipeThrough(new DecompressionStream("deflate"));
    const fields=new Uint8Array(await new Response(stream).arrayBuffer());
    const stride=48*48*72;
    if (fields.length!==meta.steps.length*stride) throw Error("Field size");
    for (let round=0;round<2;round++) {
        for (let i=stride;i<fields.length;i++) fields[i]+=fields[i-stride];
    }
    if (await hash(fields)!==meta.decodedSha256) throw Error("Decoded volume");
    const rows=new TextDecoder().decode(times).trim().split(/\r?\n/).slice(1).map(x=>x.split(",").map(Number));
    const single=rows.filter(r=>r[0]===2), team=rows.filter(r=>r[0]===4);
    if (single.length!==600 || team.length!==600) throw Error("Missing frame timing");
    const ahead=team.map(row=>single.filter(one=>one[9]-single[0][9]<=row[9]-team[0][9]).length);
    const show=i=>{
        const j=i+1, row=team[i];
        draw(j,fields,meta);
        $("timeline").value=j;
        $("step").textContent="STEP "+String(j).padStart(3,"0")+" / 600";
        $("clock").textContent="CFD "+(j/262.144).toFixed(3)+" ms";
        $("bar3").style.width=j/6+"%";
        $("bar1").style.width=ahead[i]/6+"%";
        $("count3").textContent=j+" / 600   ·   P99 16.67 ms";
        $("count1").textContent=ahead[i]+" / 600   ·   P99 33.33 ms";
        $("timings").textContent=(zh?"场数据 ":"Field ")+((row[5]-row[3])/1e6).toFixed(2)+" ms    /    GPU "+((row[8]-row[7])/1e6).toFixed(2)+" ms";
    };
    function tick(t) {
        if (active && !document.hidden) {
            if (playing && last) position=(position+Math.min(t-last,250)*.06*Number($("rate").value))%600;
            if (dirty || playing) show(Math.floor(position));
            dirty=false;
            last=t;
        } else last=0;
        requestAnimationFrame(tick);
    }
    $("player").hidden=false;
    $("status").hidden=true;
    requestAnimationFrame(tick);
}
function choose(explore) {
    active=explore;
    video.hidden=explore;
    $("interactive").hidden=!explore;
    $("filmNote").hidden=explore;
    $("webNote").hidden=!explore;
    $("film").setAttribute("aria-pressed",String(!explore));
    $("orbit").setAttribute("aria-pressed",String(explore));
    if (!explore) {
        if (!reduced) video.play().catch(()=>{});
        return;
    }
    video.pause();
    dirty=true;
    if (started || loading) return;
    loading=true;
    init().then(()=>{started=true;}).catch(err=>{
        console.error(err);
        $("status").textContent=zh?"无法载入三维回放，请使用实测视频。":"3D is unavailable here. Watch the recorded replay instead.";
    }).finally(()=>{loading=false;});
}
$("orbit").onclick=()=>choose(true);
$("film").onclick=()=>choose(false);
$("play").onclick=()=>{playing=!playing; last=0; language();};
$("timeline").oninput=e=>{playing=false;position=Number(e.target.value)-1;language();};
$("mirror").onchange=$("cuts").onchange=()=>{dirty=true;};
$("reset").onclick=()=>{angle=0;pitch=1.74;dirty=true;};
canvas.onpointerdown=e=>{finger=[e.clientX,e.clientY];canvas.setPointerCapture(e.pointerId);};
canvas.onlostpointercapture=()=>{finger=null;};
canvas.onpointermove=e=>{
    if (!finger) return;
    angle-=(e.clientX-finger[0])*.009;
    pitch=clamp(pitch+(e.clientY-finger[1])*.024,.15,4.4);
    finger=[e.clientX,e.clientY];
    dirty=true;
};
canvas.onkeydown=e=>{
    if (e.key===" ") $("play").click();
    else if (e.key==="ArrowLeft") angle-=.09;
    else if (e.key==="ArrowRight") angle+=.09;
    else if (e.key==="ArrowUp") pitch=clamp(pitch+.2,.15,4.4);
    else if (e.key==="ArrowDown") pitch=clamp(pitch-.2,.15,4.4);
    else return;
    e.preventDefault();
    dirty=true;
};
if (location.hash==="#3d") choose(true);

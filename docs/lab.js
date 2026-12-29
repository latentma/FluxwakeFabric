'use strict';
const $ = id => document.getElementById(id);
const rows = [[192,1,"Local",585.645306,5.198375],[192,2,"TCP",198.625977,6.500958],[192,2,"RDMA",388.579225,4.754333],[192,3,"TCP",266.086278,5.283459],[192,3,"RDMA",318.496062,4.162709],[288,1,"Local",225.000094,5.480875],[288,2,"TCP",198.13434,7.075917],[288,2,"RDMA",213.023586,7.304417],[288,3,"TCP",281.491357,5.820167],[288,3,"RDMA",311.070771,6.142167],[384,1,"Local",101.065121,10.91925],[384,2,"TCP",77.823328,16.575125],[384,2,"RDMA",119.775436,9.749833],[384,3,"TCP",168.901619,9.541708],[384,3,"RDMA",177.020512,7.464291]];
const copy = [...document.querySelectorAll('[data-zh]')].map(e=>[e,e.textContent]);
let zh = location.hash==='#zh' || (!location.hash && navigator.language.startsWith('zh'));
let machines = 3, star = false, size = 384;
const t = (en,cn)=>zh ? cn : en;
const press = (el,on)=>el.setAttribute('aria-pressed',String(on));
const graph = () => {
  const n = machines;
  const relay = star && n>2;
  $('relay').hidden = n<3;
  press($('relay'),relay);
  [...$('machines').children].slice(0,4).forEach((e,i)=>press(e,i+1===n));
  const points = [null,[[260,132]],[[115,132],[405,132]],[[260,50],[101,216],[419,216]],[[260,44],[75,152],[260,250],[445,152]]][n];
  const edges = [];
  for(let j=1;j<n;j++) edges.push([0,j,false]);
  for(let j=1;j<n-1;j++) edges.push([j,j+1,relay]);
  const names = ['#84ead7','#c3afff','#ffc188','#ff8cbc'];
  const links = edges.map(([a,b,skip])=>skip?'':`<line x1="${points[a][0]}" y1="${points[a][1]}" x2="${points[b][0]}" y2="${points[b][1]}" stroke="${a?'#cfb7ff':'#85e7db'}" stroke-width="3"/>`).join('');
  const macs = points.map(([x,y],i)=>`<g transform="translate(${x},${y})"><rect x="-61" y="-29" width="122" height="58" rx="14" fill="#172137" stroke="${names[i]}" stroke-width="1.6"/><text fill="${names[i]}" y="-5" font-size="13">GPU 0${i}</text><text fill="white" y="15" font-size="14">${i?t('Worker','工作机'):t('Controller','主机')}</text></g>`).join('');
  $('graph').innerHTML=`<svg viewBox="0 0 520 295" text-anchor="middle" role="img" aria-label="${n} Macs">${links}${macs}</svg>`;
  const count = edges.filter(a=>!a[2]).length;
  const routes = relay?t('Relay via GPU 00','主机中继'):t('Direct neighbors','邻居直连');
  $('info').textContent = n===1?t('The solver runs locally. No worker is needed.','本机独立求解，无需工作机。'):
    t(`${count} cables · ${routes}. `,`${count} 条雷电线 · ${routes}。`)+(n===4?t('Four ranks tested on TCP loopback only.','四节点已验证 TCP 回环，尚未实测四台 Mac。'):t('Use the map command to check actual routes.','使用 map 命令核对实际连线。'));
  $('workers').hidden=n===1;
  $('cmd').textContent = (n===1?'':`fluxwake-fabric discover --nodes ${n}\n`)+`fluxwake-fabric demo fluid --nodes ${n} --interactive --steps 0`;
};
function stats(){
  const subset = rows.filter(r=>r[0]===size);
  const best = Math.max(...subset.map(r=>r[3]));
  $('stats').innerHTML = subset.map(([,n,k,rate,p99])=>
    `<div class="bar ${k.toLowerCase()[0]}"><span>${n} · ${k==='Local'?t(k,'本机'):k}</span><i style="width:${rate*100/best}%"></i><b>${rate.toFixed(2)}</b><span>${p99.toFixed(2)}</span></div>`).join('');
  const speed = subset.find(r=>r[1]===3 && r[2]==='RDMA')[3]/subset[0][3];
  $('example').textContent=t(`Three Macs on RDMA delivered ${speed.toFixed(2)}× the single-Mac update rate. `,`三机 RDMA 更新率为单机的 ${speed.toFixed(2)} 倍。`)+(speed<1?t('The smaller grid runs faster locally.','这组小网格留在本机更快。'):t('This measures solver updates. Display FPS requires a separate test.','该数值衡量求解更新率，显示帧率需另外测量。'));
  [...$('sizes').children].forEach(e=>press(e,parseInt(e.textContent)===size));
}
function language(){
  document.documentElement.lang=zh?'zh':'en';
  $('compare-link').href=t('compare.html#en','compare.html#zh');
  $('lang').textContent=zh?'English':'中文';
  copy.forEach(([e,en])=>e.textContent=zh?e.dataset.zh:en);
  graph();stats();
}
$('time').oninput=()=>{
  const n=Number($('time').value);
  $('shot').src=`assets/lab-${n}.jpg`;
  $('step').textContent=[1,60,120,180,240,300][n-1]+' / 300';
};
[...$('machines').children].slice(0,4).forEach((e,i)=>e.onclick=()=>{machines=i+1;graph()});
$('relay').onclick=()=>{star=!star;graph()};
[...$('sizes').children].forEach(e=>e.onclick=()=>{size=parseInt(e.textContent);stats()});
$('lang').onclick=()=>{zh=!zh;history.replaceState(null,'',zh?'#zh':'#en');language()};
language();

// Sinuca de Bar: jazz de lounge gerado na hora pelo navegador (nada é baixado, sem direitos autorais).
// Piano, sax tenor e um contrabaixo baixinho. Liga e desliga pelo botão de música.
(function(){
  'use strict';
  const BPM=72, BEAT=60/BPM, BAR=BEAT*4, SW=2/3; // colcheia com swing (tercina)
  const PC={C:0,Db:1,D:2,Eb:3,E:4,F:5,Gb:6,G:7,Ab:8,A:9,Bb:10,B:11};
  const Q={ // voicings sem a fundamental (o baixo faz a fundamental)
    maj7:[4,7,11,14], m7:[3,7,10,14], d7:[4,10,14,21], d7b9:[4,10,13,19], m6:[3,7,9,14], m7b5:[3,6,10,13], d9:[4,10,14,19]
  };
  const TONS={maj7:[0,4,7,11],m7:[0,3,7,10],d7:[0,4,7,10],d7b9:[0,4,7,10],m6:[0,3,7,9],m7b5:[0,3,6,10],d9:[0,4,7,10]};
  const ESCALA={maj7:[0,2,4,7,9,11],m7:[0,2,3,5,7,10],d7:[0,2,4,7,9,10],d7b9:[0,1,4,7,8,10],m6:[0,2,3,5,7,9],m7b5:[0,3,5,6,10],d9:[0,2,4,7,9,10]};
  const PROGS=[
    ['F maj7','D d7b9','G m7','C d9','A m7','D d7b9','G m7','C d7'],
    ['Bb maj7','Eb d9','A m7','D d7b9','G m7','C d9','F maj7','C d7'],
    ['G m7','C d9','F maj7','D m7','G m7','C d7b9','A m7b5','D d7b9'],
    ['F maj7','F m6','E m7b5','A d7b9','D m7','G d9','G m7','C d7']
  ].map(p=>p.map(s=>{ const [r,q]=s.split(' '); return {r:PC[r],q}; }));
  const hz=m=>440*Math.pow(2,(m-69)/12);

  function motor(ctx,saida,semente){
    let s=semente||((Math.random()*1e9)|0);
    const rnd=()=>{ s=(s*1664525+1013904223)>>>0; return s/4294967296; };
    const pick=a=>a[Math.floor(rnd()*a.length)];
    // mixagem: corta graves sujos, segura os picos, sala com reverb
    const master=ctx.createGain(); master.gain.value=0.9;
    const hp=ctx.createBiquadFilter(); hp.type='highpass'; hp.frequency.value=45;
    const lp=ctx.createBiquadFilter(); lp.type='lowpass'; lp.frequency.value=7000;
    const comp=ctx.createDynamicsCompressor(); comp.threshold.value=-20; comp.ratio.value=3; comp.attack.value=0.01; comp.release.value=0.3;
    master.connect(hp); hp.connect(lp); lp.connect(comp); comp.connect(saida);
    const rev=ctx.createConvolver(), rl=Math.floor(ctx.sampleRate*2.8), ir=ctx.createBuffer(2,rl,ctx.sampleRate);
    for(let c=0;c<2;c++){ const d=ir.getChannelData(c); for(let i=0;i<rl;i++) d[i]=(rnd()*2-1)*Math.pow(1-i/rl,3.0); }
    rev.buffer=ir; const wet=ctx.createGain(); wet.gain.value=0.26; rev.connect(wet); wet.connect(master);
    const bus=(g,pan,rv)=>{ const x=ctx.createGain(); x.gain.value=g; const p=ctx.createStereoPanner?ctx.createStereoPanner():null, o=p||x;
      if(p){ x.connect(p); p.pan.value=pan; } o.connect(master); if(rv){ const r=ctx.createGain(); r.gain.value=rv; o.connect(r); r.connect(rev); } return x; };
    const piano=bus(0.55,-0.15,0.8), baixo=bus(0.30,0.05,0.2), sax=bus(0.42,0.18,1.0);
    const nl=ctx.sampleRate*2, nb=ctx.createBuffer(1,nl,ctx.sampleRate), nd=nb.getChannelData(0); for(let i=0;i<nl;i++) nd[i]=rnd()*2-1;

    // piano acústico: harmônicos com leve desafinação de cordas, agudos morrem antes, batida do martelo
    function pianoNota(m,t,dur,vel){
      const f=hz(m), a=ctx.createGain(), fim=t+Math.max(0.3,dur);
      const brilho=ctx.createBiquadFilter(); brilho.type='lowpass'; brilho.frequency.setValueAtTime(Math.min(9000,f*(6+vel*8)),t); brilho.frequency.exponentialRampToValueAtTime(Math.max(600,f*2.5),t+1.8);
      a.gain.setValueAtTime(0.0001,t); a.gain.linearRampToValueAtTime(0.16*vel,t+0.004); a.gain.exponentialRampToValueAtTime(0.06*vel,t+0.35);
      a.gain.exponentialRampToValueAtTime(0.025*vel,t+Math.max(0.5,dur)); a.gain.exponentialRampToValueAtTime(0.0001,fim+0.45);
      const parc=[[1,1],[2,0.55],[3,0.3],[4,0.16],[5,0.09],[6,0.05]];
      parc.forEach(([n,g])=>{ const fn=f*n*Math.sqrt(1+0.0004*n*n);
        [-1,1].forEach(dt=>{ if(n>3&&dt>0) return; const o=ctx.createOscillator(), og=ctx.createGain(); o.frequency.value=fn*(1+dt*0.0007);
          og.gain.setValueAtTime(g*(n>3?1:0.5),t); og.gain.exponentialRampToValueAtTime(g*0.02+0.0001,t+Math.max(0.4,2.4/n));
          o.connect(og); og.connect(brilho); o.start(t); o.stop(fim+0.5); }); });
      const src=ctx.createBufferSource(), nf=ctx.createBiquadFilter(), ng=ctx.createGain(); src.buffer=nb; nf.type='bandpass'; nf.frequency.value=f*3; nf.Q.value=1;
      ng.gain.setValueAtTime(0.05*vel,t); ng.gain.exponentialRampToValueAtTime(0.0001,t+0.03); src.connect(nf); nf.connect(ng); ng.connect(a); src.start(t,rnd()); src.stop(t+0.05);
      brilho.connect(a); a.connect(piano);
    }
    // contrabaixo dedilhado, bem atrás
    function contrabaixo(m,t,dur,vel){
      const f=hz(m), o=ctx.createOscillator(), o2=ctx.createOscillator(), g=ctx.createGain(), fl=ctx.createBiquadFilter();
      o.type='triangle'; o.frequency.setValueAtTime(f*1.01,t); o.frequency.exponentialRampToValueAtTime(f,t+0.05); o2.frequency.value=f;
      fl.type='lowpass'; fl.frequency.setValueAtTime(700,t); fl.frequency.exponentialRampToValueAtTime(320,t+0.3);
      g.gain.setValueAtTime(0.0001,t); g.gain.linearRampToValueAtTime(0.5*vel,t+0.015); g.gain.exponentialRampToValueAtTime(0.2*vel,t+0.2); g.gain.exponentialRampToValueAtTime(0.0001,t+dur*0.98);
      o.connect(fl); o2.connect(fl); fl.connect(g); g.connect(baixo); [o,o2].forEach(x=>{ x.start(t); x.stop(t+dur); });
    }
    // sax tenor: serra filtrada com formantes, sopro, subida de afinação no ataque e vibrato nas notas longas
    function saxNota(m,t,dur,vel){
      const f=hz(m), fim=t+dur, o=ctx.createOscillator(), o2=ctx.createOscillator(), mix=ctx.createGain();
      o.type='sawtooth'; o2.type='square'; o2.frequency.value=f; const g2=ctx.createGain(); g2.gain.value=0.25;
      o.frequency.setValueAtTime(f*0.982,t); o.frequency.exponentialRampToValueAtTime(f,t+0.07); o2.frequency.setValueAtTime(f*0.982,t); o2.frequency.exponentialRampToValueAtTime(f,t+0.07);
      const vb=ctx.createOscillator(), vg=ctx.createGain(); vb.frequency.value=5.1; vg.gain.setValueAtTime(0,t); vg.gain.linearRampToValueAtTime(dur>0.7?f*0.011:f*0.003,t+Math.min(dur,0.9));
      vb.connect(vg); vg.connect(o.frequency); vg.connect(o2.frequency);
      const lp=ctx.createBiquadFilter(); lp.type='lowpass'; lp.Q.value=0.7;
      lp.frequency.setValueAtTime(600,t); lp.frequency.linearRampToValueAtTime(1300+1500*vel,t+0.08); lp.frequency.linearRampToValueAtTime(1000+900*vel,fim);
      const f1=ctx.createBiquadFilter(); f1.type='peaking'; f1.frequency.value=520; f1.Q.value=1.4; f1.gain.value=7;
      const f2=ctx.createBiquadFilter(); f2.type='peaking'; f2.frequency.value=1500; f2.Q.value=2; f2.gain.value=5;
      const a=ctx.createGain(); a.gain.setValueAtTime(0.0001,t); a.gain.linearRampToValueAtTime(0.11*vel,t+0.05); a.gain.linearRampToValueAtTime(0.085*vel,t+0.25);
      a.gain.setValueAtTime(0.085*vel,Math.max(t+0.26,fim-0.08)); a.gain.linearRampToValueAtTime(0.0001,fim+0.06);
      o.connect(mix); o2.connect(g2); g2.connect(mix); mix.connect(lp); lp.connect(f1); f1.connect(f2); f2.connect(a); a.connect(sax);
      const src=ctx.createBufferSource(), bf=ctx.createBiquadFilter(), bg=ctx.createGain(); src.buffer=nb; bf.type='bandpass'; bf.frequency.value=2200; bf.Q.value=0.8;
      bg.gain.setValueAtTime(0.0001,t); bg.gain.linearRampToValueAtTime(0.035*vel,t+0.04); bg.gain.linearRampToValueAtTime(0.012*vel,t+0.2); bg.gain.linearRampToValueAtTime(0.0001,fim+0.05);
      src.connect(bf); bf.connect(bg); bg.connect(sax); src.start(t,rnd()); src.stop(fim+0.1);
      [o,o2,vb].forEach(x=>{ x.start(t); x.stop(fim+0.1); });
    }

    let prog=pick(PROGS), barra=0, nota=66, fraseAte=-1, descanso=0;
    const raiz=c=>c.r+36<40?c.r+36:c.r+24;
    function voicing(c){ const iv=Q[c.q]; let base=c.r+48; while(base+iv[0]<52) base+=12; while(base+iv[0]>59) base-=12; return iv.map(i=>base+i); }
    const naEscala=(c,m,tons)=>(tons?TONS[c.q]:ESCALA[c.q]).some(x=>((m-c.r-x)%12+12)%12===0);
    function perto(c,alvo,tons){ let melhor=alvo, d=99; for(let o=56;o<=78;o++){ if(naEscala(c,o,tons)&&Math.abs(o-alvo)<d){ d=Math.abs(o-alvo); melhor=o; } } return melhor; }
    function tocaBarra(t){
      const i=barra%8; if(i===0&&barra>0&&rnd()<0.5) prog=pick(PROGS);
      const c=prog[i], prox=prog[(i+1)%8];
      // contrabaixo: fundamental e quinta, às vezes andando
      const r=raiz(c), alvo=raiz(prox);
      if(rnd()<0.55){ contrabaixo(r,t,BEAT*2,1); contrabaixo(r+pick([7,7,4,3]),t+2*BEAT,BEAT*2,0.85); }
      else [r,r+pick([TONS[c.q][1],TONS[c.q][2]]),r+TONS[c.q][2],alvo+pick([-1,1])].forEach((m,k)=>contrabaixo(m,t+k*BEAT,BEAT,k?0.8:1));
      // piano: acordes longos e macios, às vezes um arpejo quando o sax descansa
      const v=voicing(c), fala=barra<=fraseAte;
      const ritmos=fala?[[[0,3.5]],[[0,1.8],[2,1.8]],[[SW,3.2]],[[0,1.4],[2+SW,1.2]]]:[[[0,1.8],[2,1.8]],[[0,3.5]],[[0,0.9],[1+SW,1],[3,0.9]]];
      pick(ritmos).forEach(([p,d])=>{ const vel=0.55+rnd()*0.2; v.forEach((m,k)=>pianoNota(m,t+p*BEAT+k*0.012,d*BEAT,vel*(k===v.length-1?1:0.8))); });
      pianoNota(r+12,t,BEAT*3,0.4);
      if(!fala&&rnd()<0.6){ const arp=[...v,v[1]+12,v[2]+12].slice(0,5); arp.forEach((m,k)=>pianoNota(m+12,t+(2+k*SW*0.5)*BEAT,BEAT*1.2,0.45)); }
      // sax: frases de 1 a 3 compassos, depois respira
      if(barra>fraseAte){ if(descanso>0) descanso--; else if(rnd()<0.75){ fraseAte=barra+Math.floor(rnd()*3); } }
      if(barra<=fraseAte){
        const ritmo=pick([
          [[0,1.5],[1.5+SW-1,0.5],[2,2]],
          [[SW,0.8],[1+SW,0.8],[2+SW,1.3]],
          [[0,0.6],[SW,0.6],[1,1],[2,1],[3,1]],
          [[0,3.5]],
          [[1,1],[2,0.5],[2+SW,0.4],[3,1]],
          [[0,1],[1,0.5],[1+SW,1.2],[3,0.9]]]);
        ritmo.forEach(([p,d],k)=>{ const forte=p===0||p===2; let al=nota+pick([-2,-1,1,2,0,-3,3]);
          al=Math.max(58,Math.min(75,al)); if(al>=74&&rnd()<0.6) al-=4; if(al<=59&&rnd()<0.6) al+=4;
          nota=perto(c,al,forte); saxNota(nota,t+p*BEAT,d*BEAT*0.98,0.75+rnd()*0.25); });
        if(barra===fraseAte){ descanso=1+Math.floor(rnd()*2); nota=perto(c,64+Math.floor(rnd()*7),true); }
      }
      barra++;
    }
    return {tocaBarra,master};
  }

  // ---- reprodução ao vivo ----
  let ctx=null, eng=null, vol=null, prox=0, timer=null, ligada=false;
  const VOL=(document.documentElement.dataset.musica==='baixo')?0.18:0.32;
  function agenda(){ if(!ctx||ctx.state!=='running') return; while(prox<ctx.currentTime+1.6){ eng.tocaBarra(prox); prox+=BAR; } }
  function liga(){
    try{
      if(!ctx){ const AC=window.AudioContext||window.webkitAudioContext; if(!AC) return false; ctx=new AC(); vol=ctx.createGain(); vol.gain.value=0; vol.connect(ctx.destination); eng=motor(ctx,vol); }
      if(ctx.state==='suspended') ctx.resume();
      prox=Math.max(prox,ctx.currentTime+0.15);
      vol.gain.cancelScheduledValues(ctx.currentTime); vol.gain.setValueAtTime(vol.gain.value,ctx.currentTime); vol.gain.linearRampToValueAtTime(VOL,ctx.currentTime+1.5);
      clearInterval(timer); timer=setInterval(agenda,200); agenda(); ligada=true; pinta(); return true;
    }catch(e){ return false; }
  }
  function desliga(){
    ligada=false; pinta(); if(!ctx) return;
    vol.gain.cancelScheduledValues(ctx.currentTime); vol.gain.setValueAtTime(vol.gain.value,ctx.currentTime); vol.gain.linearRampToValueAtTime(0,ctx.currentTime+0.6);
    clearInterval(timer); timer=null; setTimeout(()=>{ if(!ligada&&ctx) ctx.suspend(); },700);
  }
  const salva=v=>{ try{ localStorage.setItem('sinuca-musica',v?'1':'0'); }catch(e){} };
  const quer=()=>{ try{ return localStorage.getItem('sinuca-musica')==='1'; }catch(e){ return false; } };
  function alterna(){ if(ligada){ desliga(); salva(false); } else { if(liga()) salva(true); } }
  function pinta(){ document.querySelectorAll('[data-musica]').forEach(b=>{ b.setAttribute('aria-pressed',ligada?'true':'false'); b.title=ligada?'Desligar a música':'Ligar a música'; b.setAttribute('aria-label',b.title); b.classList.toggle('on',ligada); }); }
  document.addEventListener('click',e=>{ const b=e.target.closest('[data-musica]'); if(b){ e.preventDefault(); alterna(); } });
  // quem deixou ligada: volta a tocar no primeiro toque (o navegador só libera som depois de um toque)
  if(quer()){ const primeiro=e=>{ if(e.target.closest&&e.target.closest('[data-musica]')) return; if(!ligada) liga(); tira(); };
    const tira=()=>['pointerdown','keydown'].forEach(n=>document.removeEventListener(n,primeiro,true));
    ['pointerdown','keydown'].forEach(n=>document.addEventListener(n,primeiro,true)); }
  document.addEventListener('visibilitychange',()=>{ if(!ctx) return; if(document.hidden){ clearInterval(timer); timer=null; ctx.suspend(); } else if(ligada){ ctx.resume().then(()=>{ prox=Math.max(prox,ctx.currentTime+0.1); clearInterval(timer); timer=setInterval(agenda,200); agenda(); }); } });
  document.addEventListener('DOMContentLoaded',pinta); pinta();
  window.SinucaMusica={liga,desliga,alterna,get ligada(){ return ligada; },
    // para gerar uma amostra fora do ar (OfflineAudioContext)
    renderiza:async(seg,semente)=>{ const sr=44100, oc=new OfflineAudioContext(2,Math.ceil(sr*seg),sr), g=oc.createGain(); g.gain.value=0.32; g.connect(oc.destination);
      const m=motor(oc,g,semente||1234); for(let t=0.1;t<seg-0.5;t+=BAR) m.tocaBarra(t); return oc.startRendering(); }};
})();

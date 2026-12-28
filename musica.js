// Sinuca de Bar: jazz de lounge gerado na hora pelo navegador (nada é baixado, sem direitos autorais).
// Piano elétrico, contrabaixo andando, vassourinha e vibrafone. Liga e desliga pelo botão de música.
(function(){
  'use strict';
  const BPM=84, BEAT=60/BPM, BAR=BEAT*4, SW=2/3; // colcheia com swing (tercina)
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
    // efeitos
    const master=ctx.createGain(); master.gain.value=0.9;
    const comp=ctx.createDynamicsCompressor(); comp.threshold.value=-20; comp.ratio.value=3; comp.attack.value=0.01; comp.release.value=0.25;
    const lp=ctx.createBiquadFilter(); lp.type='lowpass'; lp.frequency.value=6500;
    const hp=ctx.createBiquadFilter(); hp.type='highpass'; hp.frequency.value=45;
    master.connect(hp); hp.connect(lp); lp.connect(comp); comp.connect(saida);
    const rev=ctx.createConvolver(), rl=Math.floor(ctx.sampleRate*2.4), ir=ctx.createBuffer(2,rl,ctx.sampleRate);
    for(let c=0;c<2;c++){ const d=ir.getChannelData(c); for(let i=0;i<rl;i++) d[i]=(rnd()*2-1)*Math.pow(1-i/rl,3.2); }
    rev.buffer=ir; const wet=ctx.createGain(); wet.gain.value=0.22; rev.connect(wet); wet.connect(master);
    const bus=(g,pan,rv)=>{ const x=ctx.createGain(); x.gain.value=g; const p=ctx.createStereoPanner?ctx.createStereoPanner():null;
      if(p){ p.pan.value=pan; x.connect(p); p.connect(master); if(rv){ const r=ctx.createGain(); r.gain.value=rv; p.connect(r); r.connect(rev); } }
      else { x.connect(master); if(rv){ const r=ctx.createGain(); r.gain.value=rv; x.connect(r); r.connect(rev); } }
      return x; };
    const piano=bus(0.50,-0.18,0.9), baixo=bus(0.42,0.04,0.25), bat=bus(0.9,0.12,0.5), vib=bus(0.42,0.28,1.1);
    // tremolo do piano elétrico
    const trem=ctx.createOscillator(), tg=ctx.createGain(); trem.frequency.value=4.6; tg.gain.value=0.10; trem.connect(tg); tg.connect(piano.gain); trem.start();
    const nl=ctx.sampleRate*2, nb=ctx.createBuffer(1,nl,ctx.sampleRate), nd=nb.getChannelData(0); for(let i=0;i<nl;i++) nd[i]=rnd()*2-1;

    function rhodes(m,t,dur,vel){
      const f=hz(m), car=ctx.createOscillator(), mod=ctx.createOscillator(), mg=ctx.createGain(), a=ctx.createGain();
      car.frequency.value=f; mod.frequency.value=f; mod.connect(mg); mg.connect(car.frequency);
      mg.gain.setValueAtTime(f*1.4*vel,t); mg.gain.exponentialRampToValueAtTime(f*0.08+0.01,t+0.5);
      const h=ctx.createOscillator(), hg=ctx.createGain(); h.frequency.value=f*2; hg.gain.setValueAtTime(0.12*vel,t); hg.gain.exponentialRampToValueAtTime(0.001,t+0.35); h.connect(hg); hg.connect(a);
      a.gain.setValueAtTime(0.0001,t); a.gain.linearRampToValueAtTime(0.22*vel,t+0.006); a.gain.exponentialRampToValueAtTime(0.09*vel,t+0.6);
      const fim=t+Math.max(0.25,dur); a.gain.setValueAtTime(0.09*vel*Math.exp(-Math.max(0,dur-0.6)*0.8),fim); a.gain.exponentialRampToValueAtTime(0.0001,fim+0.35);
      car.connect(a); a.connect(piano);
      [car,mod,h].forEach(o=>{ o.start(t); o.stop(fim+0.4); });
    }
    function contrabaixo(m,t,vel){
      const f=hz(m), o=ctx.createOscillator(), o2=ctx.createOscillator(), g=ctx.createGain(), fl=ctx.createBiquadFilter();
      o.type='triangle'; o.frequency.setValueAtTime(f*1.012,t); o.frequency.exponentialRampToValueAtTime(f,t+0.05); o2.frequency.value=f;
      fl.type='lowpass'; fl.frequency.setValueAtTime(900,t); fl.frequency.exponentialRampToValueAtTime(380,t+0.3); fl.Q.value=0.8;
      g.gain.setValueAtTime(0.0001,t); g.gain.linearRampToValueAtTime(0.5*vel,t+0.012); g.gain.exponentialRampToValueAtTime(0.22*vel,t+0.18); g.gain.exponentialRampToValueAtTime(0.0001,t+BEAT*0.98);
      o.connect(fl); o2.connect(fl); fl.connect(g); g.connect(baixo);
      [o,o2].forEach(x=>{ x.start(t); x.stop(t+BEAT); });
    }
    function ruido(t,dur,tipo,freq,q,ganho,ataque){
      const src=ctx.createBufferSource(); src.buffer=nb; const f=ctx.createBiquadFilter(), g=ctx.createGain();
      f.type=tipo; f.frequency.value=freq; f.Q.value=q;
      g.gain.setValueAtTime(0.0001,t); g.gain.linearRampToValueAtTime(ganho,t+(ataque||0.003)); g.gain.exponentialRampToValueAtTime(0.0001,t+dur);
      src.connect(f); f.connect(g); g.connect(bat); src.start(t,rnd()*1.5); src.stop(t+dur+0.02);
    }
    const ride=(t,v)=>{ ruido(t,0.5,'bandpass',6800,0.45,0.30*v); ruido(t,0.14,'highpass',9500,0.7,0.14*v); };
    const vassoura=(t,v)=>ruido(t,BEAT*0.9,'bandpass',3200,0.5,0.11*v,0.07);
    const chimbal=t=>ruido(t,0.06,'highpass',7000,0.8,0.16);
    function bumbo(t){ const o=ctx.createOscillator(), g=ctx.createGain(); o.frequency.setValueAtTime(95,t); o.frequency.exponentialRampToValueAtTime(48,t+0.12);
      g.gain.setValueAtTime(0.0001,t); g.gain.linearRampToValueAtTime(0.07,t+0.004); g.gain.exponentialRampToValueAtTime(0.0001,t+0.2); o.connect(g); g.connect(bat); o.start(t); o.stop(t+0.25); }
    function vibrafone(m,t,dur){
      const f=hz(m), a=ctx.createGain(), o=ctx.createOscillator(), o4=ctx.createOscillator(), g4=ctx.createGain(), mt=ctx.createOscillator(), mtg=ctx.createGain();
      o.frequency.value=f; o4.frequency.value=f*4; g4.gain.setValueAtTime(0.25,t); g4.gain.exponentialRampToValueAtTime(0.001,t+0.25);
      mt.frequency.value=5.2; mtg.gain.value=0.05; mt.connect(mtg); mtg.connect(a.gain);
      a.gain.setValueAtTime(0.0001,t); a.gain.linearRampToValueAtTime(0.2,t+0.004); a.gain.exponentialRampToValueAtTime(0.0001,t+Math.max(0.5,dur)+1.0);
      o.connect(a); o4.connect(g4); g4.connect(a); a.connect(vib);
      const fim=t+Math.max(0.5,dur)+1.1; [o,o4,mt].forEach(x=>{ x.start(t); x.stop(fim); });
    }

    let prog=pick(PROGS), barra=0, ultimo=null, melodiaAte=-1, nota=72;
    const raiz=c=>c.r+36<40?c.r+36:c.r+24; // baixo entre 36 e 47 (aprox.)
    function voicing(c){ const iv=Q[c.q]; let base=c.r+48; while(base+iv[0]<51) base+=12; while(base+iv[0]>58) base-=12; return iv.map(i=>base+i); }
    function tocaBarra(t){
      const i=barra%8; if(i===0&&barra>0&&rnd()<0.5) prog=pick(PROGS);
      const c=prog[i], prox=prog[(i+1)%8];
      // baixo andando
      const r=raiz(c), tons=TONS[c.q], alvo=raiz(prox);
      const b2=r+pick([tons[1],tons[2],tons[2]]), b3=r+pick([tons[2],tons[3],12]);
      const b4=alvo+pick([-1,1,-1,2,-2]);
      [r,b2,b3,b4].forEach((m,k)=>contrabaixo(m,t+k*BEAT,k===0?1:0.85+rnd()*0.1));
      // bateria: ride "tchin tchin-ga", chimbal no 2 e 4, vassourinha e bumbo leve
      [[0,1],[1,0.9],[1+SW,0.6],[2,0.95],[3,0.9],[3+SW,0.6]].forEach(([p,v])=>ride(t+p*BEAT,v*(0.85+rnd()*0.2)));
      [1,3].forEach(p=>{ chimbal(t+p*BEAT); });
      [0,1,2,3].forEach(p=>vassoura(t+p*BEAT,p%2?1:0.7));
      if(rnd()<0.5) bumbo(t); if(rnd()<0.25) bumbo(t+2*BEAT);
      // piano: acordes com antecipação
      const v=voicing(c), ritmos=[[[0,1.6]],[[0,0.9],[2+SW,1.2]],[[SW,1.2],[2+SW,1]],[[0,0.6],[1+SW,0.6],[3+SW,1.2]],[[1+SW,2]],[[0,2.5]]];
      pick(ritmos).forEach(([p,d])=>{ const vel=0.75+rnd()*0.25; v.forEach((m,k)=>rhodes(m,t+p*BEAT+k*0.008,d*BEAT,vel*(k===v.length-1?1:0.85))); });
      // vibrafone: frases curtas de vez em quando
      if(barra>melodiaAte&&rnd()<0.22) melodiaAte=barra+1+Math.floor(rnd()*3);
      if(barra<=melodiaAte){
        const esc=ESCALA[c.q].map(x=>x+c.r), pos=[0,SW,1,1+SW,2,2+SW,3,3+SW].filter(()=>rnd()<0.42);
        pos.forEach(p=>{ let alvoM=nota+pick([-3,-2,-1,1,2,3,0]); alvoM=Math.max(67,Math.min(81,alvoM));
          let melhor=alvoM, dist=99; for(let o=60;o<=84;o++){ if(esc.some(e=>((o-e)%12+12)%12===0)&&Math.abs(o-alvoM)<dist){ dist=Math.abs(o-alvoM); melhor=o; } }
          nota=melhor; vibrafone(nota,t+p*BEAT,pick([0.4,0.6,1])*BEAT); });
      }
      ultimo=c; barra++;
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

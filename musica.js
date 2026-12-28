// Sinuca de Bar: música de fundo. Faixa "Jazz Lounge Elevator Music" (hitslab, Pixabay, licença Pixabay:
// uso comercial liberado, sem precisar de crédito). Toca em loop, emendando o fim no começo sem buraco.
(function(){
  'use strict';
  const ARQ='musica-bar.mp3', XF=3; // segundos de emenda entre o fim e o começo
  const VOL=(document.documentElement.dataset.musica==='baixo')?0.22:0.38;
  let ctx=null, vol=null, buf=null, carregando=null, prox=0, timer=null, ligada=false, fontes=[];
  function carrega(){
    if(buf) return Promise.resolve(buf);
    if(!carregando) carregando=fetch(ARQ).then(r=>{ if(!r.ok) throw new Error('sem música'); return r.arrayBuffer(); })
      .then(a=>new Promise((ok,erro)=>ctx.decodeAudioData(a,ok,erro))).then(b=>{ buf=b; return b; }).catch(e=>{ carregando=null; throw e; });
    return carregando;
  }
  function toca(t){
    const src=ctx.createBufferSource(), g=ctx.createGain(), d=buf.duration;
    src.buffer=buf; src.connect(g); g.connect(vol);
    g.gain.setValueAtTime(0.0001,t); g.gain.linearRampToValueAtTime(1,t+XF); g.gain.setValueAtTime(1,t+d-XF); g.gain.linearRampToValueAtTime(0.0001,t+d);
    src.start(t); src.stop(t+d+0.05); fontes.push(src); src.onended=()=>{ fontes=fontes.filter(x=>x!==src); };
    return t+d-XF;
  }
  function agenda(){ if(!ctx||!buf||ctx.state!=='running') return; while(prox<ctx.currentTime+4) prox=toca(prox); }
  function liga(){
    try{
      if(!ctx){ const AC=window.AudioContext||window.webkitAudioContext; if(!AC) return false; ctx=new AC(); vol=ctx.createGain(); vol.gain.value=0; vol.connect(ctx.destination); }
      if(ctx.state==='suspended') ctx.resume();
      ligada=true; pinta();
      carrega().then(()=>{ if(!ligada) return;
        if(!fontes.length) prox=ctx.currentTime+0.1;
        vol.gain.cancelScheduledValues(ctx.currentTime); vol.gain.setValueAtTime(vol.gain.value,ctx.currentTime); vol.gain.linearRampToValueAtTime(VOL,ctx.currentTime+1.5);
        clearInterval(timer); timer=setInterval(agenda,1000); agenda(); }).catch(()=>{ ligada=false; pinta(); });
      return true;
    }catch(e){ return false; }
  }
  function desliga(){
    ligada=false; pinta(); if(!ctx) return;
    vol.gain.cancelScheduledValues(ctx.currentTime); vol.gain.setValueAtTime(vol.gain.value,ctx.currentTime); vol.gain.linearRampToValueAtTime(0,ctx.currentTime+0.8);
    clearInterval(timer); timer=null; setTimeout(()=>{ if(!ligada&&ctx) ctx.suspend(); },900);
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
  // aba em segundo plano: pausa tudo; ao voltar, continua de onde parou
  document.addEventListener('visibilitychange',()=>{ if(!ctx) return; if(document.hidden) ctx.suspend(); else if(ligada) ctx.resume(); });
  document.addEventListener('DOMContentLoaded',pinta); pinta();
  window.SinucaMusica={liga,desliga,alterna,get ligada(){ return ligada; }, get tocando(){ return !!(ctx&&ctx.state==='running'&&fontes.length); }};
})();

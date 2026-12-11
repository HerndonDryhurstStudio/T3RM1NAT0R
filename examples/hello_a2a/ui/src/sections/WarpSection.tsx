// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
import {Probe} from './Probe';
import {Lucky} from './Lucky';
import {Effects} from './Effects';
import {useState} from 'react';
import {A2aParamIndex as P, postA2aMessage as post} from '../ipc';
import {type A2aState, sendParam} from '../hooks/useA2aState';
import {MidiLearnable} from '../midi/MidiLearnable';
import styles from './WarpSection.module.css';

const profiles = [
  ['Model', .08, .85, 0, 0, 0],
  ['Etch', .08, .85, 0, .25, .21],
  ['Fracture', .08, 1, 0, .63, .58],
] as const;

export function WarpSection({state}: {state: A2aState}) {
  const [open, setOpen] = useState(true);
  const [hint,setHint]=useState('');
  const [probing,setProbing]=useState(false);
  const p = state.params;
  const fixed = !!p[P.WarpFixed];
  const modes = state.warpModes ?? [];
  const indices = [P.CoarseStyle, P.FineStyle, P.Latent, P.Bite, P.Alloy];
  const values = indices.map((k,i) => (p[k] ?? 0) * (i < 2 ? -1 : 1));
  const update = (i: number, v: number) => {
    if (i < 2) {
      if (p[P.StyleLinked]) sendParam(P.StyleLinked, 0);
      sendParam(indices[i], -v);
    } else sendParam(indices[i], v);
  };
  const sliders = [
    ['coarseStyle','Form','Change the larger rhythmic and harmonic gestures. Keep near zero to favour A.'],
    ['fineStyle','Texture','Positive pushes away from B. Negative borrows its texture. Zero uses A alone.'],
    ['latent','Latent','Bend the style vector toward (−) or away from (+) B. With A alone, bend against its coarse style.'],
    ['bite','Bite','Parallel saturation of the generated sound’s upper frequencies.'],
    ['alloy','Alloy','Ring modulation tuned to three peaks measured in audio source A.'],
  ];
  return <section className={styles.warp} aria-label="Warp">
    <div className={styles.head}>
      <button className={styles.title} aria-expanded={open} onClick={()=>setOpen(!open)}>WARP <span>{open?'−':'+'}</span></button>
      <button className={styles.hold} aria-pressed={fixed} onClick={()=>sendParam(P.WarpFixed,fixed?0:1)}>
        <i/>{fixed?'Fixed style':'Live mirror'}
      </button>
      {fixed && <Effects state={state}/>}
      {fixed && <Lucky state={state}/>}
      {fixed && <button className={styles.recipe} aria-pressed={probing}
        title="Explore repeatable directions from the current prompt"
        onClick={()=>{setOpen(true);setProbing(!probing);setHint('')}}>Probe</button>}
      <div className={styles.space}/>
      {fixed && profiles.map(([name,...recipe])=>
        <button key={name} className={styles.recipe} aria-pressed={recipe.every((v,i)=>Math.abs(values[i]-v)<.005)}
          onClick={()=>recipe.forEach((v,i)=>update(i,v))}>{name}</button>)}
    </div>
    {open && fixed && <>
      {probing ? <Probe state={state}/> : <div className={styles.fields}>
        <div className={styles.sources}>
          <div className={styles.file}><b>A</b><button title="Load the first ten seconds of a recording" disabled={state.isLoading} onClick={()=>post({type:'loadAudioPrompt'})}>
            {state.warpBusyA?'Analysing…':state.warpSource||state.currentPrompt?.name||'Choose source'}</button></div>
          <div className={styles.file}><b>B</b><button title="Optional recording to repel or blend with" disabled={state.isLoading} onClick={()=>post({type:'warpB'})}>
            {state.warpBusyB?'Analysing…':state.warpB||'Add contrast'}</button>
            {(state.warpB||state.warpBusyB) && <button aria-label="Clear contrast" onClick={()=>post({type:'clearWarpB'})}>×</button>}</div>
          <div className={styles.freq}>{modes.length ? 'Alloy  '+modes.map(Math.round).join(' · ')+' Hz' : 'Audio A tunes Alloy'}</div>
        </div>
        <div className={styles.bank}>
          {sliders.map(([id,label,tip],i)=><MidiLearnable key={id} id={id}>
            <label className={styles.slider} onMouseEnter={()=>setHint(tip)} onMouseLeave={()=>setHint('')}>
              <span>{label}</span>
              <input aria-label={label} type="range" min={i<3?-1:0} max={1} step={.01}
                disabled={i===4&&!modes.length} value={values[i]}
                onDoubleClick={()=>update(i,0)} onChange={e=>update(i,Number(e.target.value))}/>
              <output>{i===4&&!modes.length?'—':(i<3&&values[i]>0?'+':'')+Math.round(values[i]*100)}</output>
            </label>
          </MidiLearnable>)}
        </div>
      </div>}
      <div className={styles.hint}>{state.warpError || state.luckyError || (values[2] && state.latentStatus===-1?'Latent unavailable. Check the style source.':'') || hint ||
        (probing && !state.currentPrompt?'Choose an audio clip, text prompt or preset to explore.':'') ||
        (state.luckyBusy && probing?'Mapping a point from A…':'') ||
        (state.probeIndex ? 'A → '+state.luckyName+'   ·   '+(values[2]?'Latent is applied after Probe.':'Undo steps back. Shift-click undo for A.'):'') ||
        (probing ? state.probePin?'Repel moves away from '+state.probePin+'. Load a different A to compare.':'Pin A, then load another prompt to push away from it. Original returns to A.':'') ||
        (state.luckyBusy?'Finding a nearby style…':state.luckyName?'A → '+state.luckyName+'   ·   Click the clover to try another. Shift-click undo to return to A.':'') || (state.mirrorGuided===false?'Model contrast unavailable for this model.':
        state.warpB?'Form & Texture     − blend B     ·     0 source A     ·     + repel B':'A uses the first 10 seconds. Add B to blend (−) or repel (+).')}</div>
    </>}
    {open && !fixed && <div className={styles.hint}>Live input guides the style. Turn Fixed style back on to recall A and B.</div>}
  </section>;
}

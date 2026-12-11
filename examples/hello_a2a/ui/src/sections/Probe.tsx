// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
import {A2aParamIndex as P, postA2aMessage as post} from '../ipc';
import type {A2aState} from '../hooks/useA2aState';
import styles from './WarpSection.module.css';

const paths = [
  ['Outlier', 'Push A away from the average of the factory styles.'],
  ['Repel', 'Move away from the pinned prompt, or the nearest other factory style.'],
  ['Sideways', 'Follow the difference between two nearby styles, across the path away from the average.'],
] as const;
const depths = ['Nudge', 'Push', 'Far'];

export function Probe({state}: {state:A2aState}) {
  const point=state.probeIndex ?? 0;
  const source=state.warpSource || state.currentPrompt?.name;
  const pin=state.probePin;
  const busy=state.luckyBusy || state.isLoading;
  const disabled=busy || !state.presetSaveable;
  const sameResolution=state.params[P.StyleResolution]===state.probeResolution;
  return <div className={styles.fields} role="group" aria-label="Latent probe">
    <div className={styles.sources}>
      <div className={styles.probeRow}>
        <button title="Return to the original prompt before all variations" aria-pressed={!state.luckyName}
          disabled={!state.luckyName&&!state.luckyBusy} onClick={()=>post({type:'undoLucky',all:true})}>Original</button>
        <span title={source}>{source||'Load a prompt'}</span>
      </div>
      <div className={styles.probeRow}>
        <button title="Keep this original prompt as a direction to move away from, then load another prompt"
          disabled={disabled} onClick={()=>post({type:'pinProbe'})}>Pin A</button>
        <span title={pin}>{pin||'Nearest preset'}</span>
        {pin&&<button aria-label="Clear pinned prompt" disabled={busy} onClick={()=>post({type:'pinProbe',clear:true})}>×</button>}
      </div>
      <div className={styles.freq} title="Cosine similarity to A after quantization, before the Latent slider">
        {state.luckyBusy?'Mapping…':point && sameResolution && typeof state.probeSimilarity==='number'
          ? 'A similarity  '+state.probeSimilarity.toFixed(3) : (state.luckyName || 'Choose a direction')}
      </div>
    </div>
    <div className={styles.matrix}>
      {paths.map(([name,description],axis)=><div key={name} title={description}>
        <span>{name}</span>
        {depths.map((depth,i)=>{
          const id=axis*3+i+1;
          return <button key={id} className={styles.recipe} aria-label={name+' '+depth}
            aria-pressed={point===id} disabled={disabled}
            onClick={()=>post({type:'probe',point:id})}>{depth}</button>;
        })}
      </div>)}
    </div>
  </div>;
}

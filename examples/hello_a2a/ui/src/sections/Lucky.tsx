// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
import Tooltip from '@mui/material/Tooltip';
import type {A2aState} from '../hooks/useA2aState';
import {postA2aMessage as post} from '../ipc';
import {MidiLearnable} from '../midi/MidiLearnable';
import s from './WarpSection.module.css';

export function Lucky({state}:{state:A2aState}) {
  const name=state.luckyName;
  const disabled=!state.presetSaveable||state.isLoading||state.luckyBusy;
  const tip=state.luckyBusy?'Finding a nearby style…':!state.currentPrompt?
    'Choose a prompt or load A first.':'Get lucky · Try a nearby style. Each press starts from A.';
  return <div className={s.lucky}>
    <MidiLearnable id="lucky">
      <Tooltip title={tip} arrow>
        <span>
          <button aria-label="Get lucky" data-active={!!name} aria-busy={!!state.luckyBusy}
            disabled={disabled} onClick={()=>post({type:'lucky'})}>
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M11 11 Q14 18 20 21" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round"/>
              {[0,90,180,270].map(angle=><path key={angle} transform={'rotate('+angle+' 11 11)'}
                d="M10.3 10.3C7.2 10.1 1 9.5 1 6.1Q1 3.2 4 3.9Q3.8 1 6.4 1C9.7 1 10 7.4 10.3 10.3Z"/>)}
            </svg>
          </button>
        </span>
      </Tooltip>
    </MidiLearnable>
    <MidiLearnable id="undoLucky">
      <Tooltip title={name?'Undo one variation · Shift-click for original A':'Undo variation'} arrow>
        <span>
          <button aria-label="Undo variation" disabled={!name&&!state.luckyBusy}
            onClick={e=>post({type:'undoLucky',all:e.shiftKey})}>
            <svg viewBox="0 0 24 24" fill="none" aria-hidden="true">
              <path d="M8 3 3 8l5 5M4 8h10a6 6 0 1 1 0 12h-4" stroke="currentColor" strokeWidth="2.5" strokeLinecap="round" strokeLinejoin="round"/>
            </svg>
          </button>
        </span>
      </Tooltip>
    </MidiLearnable>
  </div>;
}

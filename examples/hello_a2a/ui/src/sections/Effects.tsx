// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
import {useEffect,useRef,useState} from 'react';
import {postA2aMessage as post} from '../ipc';
import type {A2aState} from '../hooks/useA2aState';
import styles from './WarpSection.module.css';

export function Effects({state}:{state:A2aState}) {
  const box=useRef<HTMLDivElement>(null);
  const [open,show]=useState(false);
  const [name,setName]=useState('');
  const [confirm,ask]=useState<'replace'|'delete'>();
  const bank=state.effects??[];
  const saved=bank.find(e=>e.name.toLowerCase()===name.trim().toLowerCase());
  useEffect(()=>{
    if(!open)return;
    const close=(e:PointerEvent)=>{if(!box.current?.contains(e.target as Node))show(false)};
    const esc=(e:KeyboardEvent)=>{if(e.key==='Escape')show(false)};
    window.addEventListener('pointerdown',close);
    window.addEventListener('keydown',esc);
    return ()=>{window.removeEventListener('pointerdown',close);window.removeEventListener('keydown',esc)};
  },[open]);
  function write(action:'replace'|'delete'|'save'){
    post({type:'effect',action,name:name.trim()});ask(undefined);setName('');
  }
  return <div ref={box} className={styles.effects}>
    <button className={styles.recipe} onClick={()=>{show(!open);ask(undefined)}} aria-expanded={open}>Effects ▾</button>
    {open && <div className={styles.pop} role="dialog" aria-label="Saved effects">
      <strong>Effects</strong> · Save five controls. Keep A and B.
      <form onSubmit={e=>{e.preventDefault();if(saved)ask('replace');else if(name.trim())write('save')}}>
        <input aria-label="Effect name" placeholder="Name this effect" maxLength={56} value={name}
          onChange={e=>{setName(e.target.value);ask(undefined)}}/>
        <button className={styles.recipe} disabled={!name.trim()}>{saved?'Replace':'Save'}</button>
      </form>
      {confirm && <div className={styles.confirm}><span>{confirm==='delete'?'Delete':'Replace'} {name}?</span>
        <button onClick={()=>write(confirm)}>Yes</button><button onClick={()=>ask(undefined)}>Cancel</button></div>}
      {state.effectsError && <p role="alert">{state.effectsError}</p>}
      <div className={styles.list}>{bank.map(e=><div key={e.name}>
        <button onClick={()=>{post({type:'effect',name:e.name,action:'apply'});show(false);setName(e.name)}}>{e.name}</button>
        <button aria-label={'Delete '+e.name} onClick={()=>{setName(e.name);ask('delete')}}>×</button></div>)}</div>
    </div>}
  </div>;
}

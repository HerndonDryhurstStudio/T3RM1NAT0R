// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
import {MidiLearnable} from '../midi/MidiLearnable';
import {useEffect,useRef,useState} from 'react';
import {LightbulbOutlined,Apps} from '@mui/icons-material';
import Tooltip from '@mui/material/Tooltip';
import {A2aButton} from '../components/A2aButton';
import {postA2aMessage as post} from '../ipc';
import {onNativeEvent,type A2aState} from '../hooks/useA2aState';
import s from './LoopBank.module.css';

export function LoopBank({state,disabled}:{state:A2aState;disabled:boolean}) {
  const [open,show]=useState(false);
  const [time,setTime]=useState(8);
  const [selection,select]=useState('');
  const [input,source]=useState(false);
  const [speed,rate]=useState(0);
  const [reverse,flip]=useState(false);
  const [repeat,cycle]=useState(false);
  const [pad,active]=useState(-1);
  const [flash,saved]=useState(false);
  const loops=state.loops??[];
  const previous=useRef<string|undefined>(undefined);
  const chosen=loops.find(item=>item.id===selection)??loops[0];
  const id=chosen?.id;
  const box=useRef<HTMLDivElement>(null);
  const [peaks,setPeaks]=useState<number[]>([]);
  const [cuts,trim]=useState<Record<string,[number,number]>>({});
  const bounds=(n:number):[number,number]=>n>0?(cuts[id+'/'+n]??[(n-1)/8,n/8]):[0,1];
  const [start,end]=bounds(pad);
  const piece={id,input,reverse,speed,pad:Math.max(pad,0),start,end};
  useEffect(()=>{
    if(!id||!open)return;
    const unsub=onNativeEvent('loopPeaks',v=>{if(v.id===id&&v.input===input)setPeaks(v.levels)});
    setPeaks([]);
    post({type:'loop',action:'peaks',id,input});
    return unsub;
  },[id,open,input]);
  useEffect(()=>{active(-1)},[id]);
  const stop=()=>{post({type:'loop',action:'stop'})};
  const play=(n:number)=>{
    if(!id||disabled)return;
    select(id);
    const [a,b]=bounds(n);
    post({type:'loop',action:'pad',id,pad:n,input,speed,reverse,repeat,start:a,end:b});
    active(n);
  };
  useEffect(()=>{
    if(!state.loops)return;
    const latest=state.loops[0]?.id??'';
    const changed=previous.current!==undefined&&previous.current!==latest;
    previous.current=latest;
    if(!changed)return;
    saved(true);
    if(!open)select(latest);
    const timer=setTimeout(()=>saved(false),1800);
    return ()=>clearTimeout(timer);
  },[state.loops?.[0]?.id,!!state.loops]);
  useEffect(()=>{
    if(!open)return;
    function close(){show(false);stop()}
    function outside(e:PointerEvent){if(!box.current?.contains(e.target as Node))close()}
    function key(e:KeyboardEvent){
      if(e.metaKey||e.ctrlKey||e.altKey||e.repeat)return;
      if(e.key==='Escape'){close();return}
      if((e.target as HTMLElement)?.matches('input,select,textarea'))return;
      if(/^[1-8]$/.test(e.key)){e.preventDefault();e.stopPropagation();play(Number(e.key))}
      if(e.key===' '){e.preventDefault();e.stopPropagation();stop()}
    }
    window.addEventListener('keydown',key,true);
    window.addEventListener('pointerdown',outside);
    return ()=>{window.removeEventListener('keydown',key,true);window.removeEventListener('pointerdown',outside)};
  },[open,id,input,reverse,repeat,speed,disabled,cuts]);
  const capture=()=>post({type:'loop',action:'capture',seconds:time});
  useEffect(()=>{
    function trigger(e:Event) {
      const action=(e as CustomEvent<string>).detail;
      if(disabled)return;
      if(action==='eureka') {
        if(state.canSave&&!state.savingLoop)capture();
      } else if(action==='stopPads')stop();
      else if(open)play(Number(action.split(':')[1]));
    }
    window.addEventListener('warp-pad',trigger);
    return ()=>window.removeEventListener('warp-pad',trigger);
  });
  const options={id,input,reverse,repeat,speed,start,end};
  function alter(next:Partial<typeof options>){
    if(state.padPlaying&&pad!==-1)post({type:'loop',action:'pad',...options,...next,pad});
  }
  return <div ref={box} className={s.wrap}>
    <MidiLearnable id="eureka"><Tooltip title={'Eureka! Save the last '+time+' seconds of input and output'} arrow>
      <span><A2aButton icon={<LightbulbOutlined/>} selected={flash||state.savingLoop}
        aria-label="Eureka! Save loop" disabled={disabled||!state.canSave||state.savingLoop}
        onClick={capture}/></span>
    </Tooltip></MidiLearnable>
    <A2aButton icon={<Apps/>} title="Loops and sample pads" aria-label="Loops and sample pads"
      aria-expanded={open} selected={open} disabled={disabled} onClick={()=>{if(open)stop();show(!open)}}/>
    {!open&&(flash||state.loopError)&&<div className={s.toast} role="status">{state.loopError||'Loop saved'}</div>}
    {open&&<div className={s.panel} role="dialog" aria-label="Loops">
      <div className={s.head}><b>LOOPS</b><span>Capture</span>
        {[2,4,8,16].map(t=><button key={t} aria-pressed={t===time} onClick={()=>setTime(t)}>{t}s</button>)}
        <button aria-label="Close loops" onClick={()=>{stop();show(false)}}>×</button></div>
      {state.loopError&&<div role="alert">{state.loopError}</div>}
      {!chosen?<div className={s.readout}>Play, then press the lightbulb to keep the last {time} seconds.</div>:<>
      <select aria-label="Saved loop" value={id} onChange={e=>{stop();select(e.target.value);e.target.blur()}}>
        {loops.map(item=><option key={item.id} value={item.id}>{new Date(item.created*1000).toLocaleString()} · {item.name} · {+item.seconds.toFixed(2)}s</option>)}
      </select>
      <div className={s.row}>
        {['Output','Input'].map((label,i)=><button key={label} aria-pressed={input===!!i} onClick={()=>{source(!!i);alter({input:!!i})}}>{label}</button>)}
        <button onClick={()=>post({type:'loop',action:'show',id,input})}>Finder</button>
      </div>
      <div className={s.scope}>
        <svg viewBox="0 0 320 60" preserveAspectRatio="none" aria-label="Recording waveform">
          <rect x={320*start} y={0} width={320*(end-start)} height={60} fill="#95ff7038" stroke="#adff83"/>
          <path stroke="#92ff60" strokeWidth="1" d={peaks.map((v,i)=>'M'+(i+.5)+' '+(30-v*.3)+'v'+Math.max(1,v*.6)).join('')}/>
        </svg>
        {pad>0&&<div className={s.trim}>{['Start','End'].map((label,i)=><label key={label}>{label}
          <input type="range" min={0} max={1} step={.001} value={i?end:start} aria-label={label+' of slice'}
            onChange={e=>{
              const v=Number(e.target.value);
              const cut:[number,number]=i?[start,Math.max(start+.005,v)]:[Math.min(end-.005,v),end];
              trim({...cuts,[id+'/'+pad]:cut});
            }}
            onPointerUp={()=>play(pad)} onKeyUp={()=>play(pad)}/>
          <output>{((i?end:start)*chosen.seconds).toFixed(2)}</output>
        </label>)}</div>}
      </div>
      <div className={s.pads}>{Array.from({length:8},(_,i)=><MidiLearnable key={i} id={'slice:'+(i+1)}><button aria-label={'Slice '+(i+1)}
        aria-pressed={pad===i+1} data-playing={state.padPlaying&&pad===i+1} onPointerDown={e=>{if(e.button===0)play(i+1)}}
        onClick={e=>{if(e.detail===0)play(i+1)}}>{i+1}</button></MidiLearnable>)}</div>
      <div className={s.row}>
        {['½×','1×','2×'].map((v,i)=><button key={v} aria-pressed={i===speed+1} onClick={()=>{rate(i-1);alter({speed:i-1})}}>{v}</button>)}
        <button aria-pressed={reverse} onClick={()=>{flip(!reverse);alter({reverse:!reverse})}}>Reverse</button>
        <button aria-pressed={repeat} onClick={()=>{cycle(!repeat);alter({repeat:!repeat})}}>Loop</button>
      </div>
      <div className={s.row}><button aria-pressed={pad===0} onClick={()=>play(0)}>▶ Full take</button>
        <MidiLearnable id="stopPads"><button onClick={stop}>■ Stop</button></MidiLearnable>
        <button onClick={()=>post({type:'loop',action:'saveSlice',...piece})}>{pad>0?'Save pad '+pad:'Save take'}</button></div>
      <div className={s.readout}>1–8 play slices · Space stops · Trim then save</div>
      </>}
    </div>}
  </div>;
}

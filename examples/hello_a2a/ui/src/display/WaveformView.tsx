// Modified by Herndon Dryhurst Studio for T3RM1NAT0R in 2026.
import {useEffect,useRef} from 'react';
import {BIN_SEC,CAPACITY,type DisplayTimeline} from './timeline';
import styles from './WaveformView.module.css';

const WINDOW_SEC=8;

// A single paired envelope. Upper and lower halves show L and R, respectively.
// The fixed power curve reveals quieter transients without auto-ranging.
export function WaveformView({display,signal,channels}:{
  display:DisplayTimeline; signal:'input'|'output';channels:1|2;
}) {
  const ref=useRef<HTMLCanvasElement>(null);
  useEffect(()=>{
    const canvas=ref.current, ctx=canvas?.getContext('2d');
    if(!canvas||!ctx)return;
    const {timeline,playhead}=display;
    let dpr=1,raf=0,previous=-1,lastBins=-1;
    const resize=new ResizeObserver(()=>{
      dpr=window.devicePixelRatio||1;
      canvas.width=Math.round(canvas.clientWidth*dpr);
      canvas.height=Math.round(canvas.clientHeight*dpr);
      previous=-1;
    });
    resize.observe(canvas);
    function draw(now:number){
      raf=requestAnimationFrame(draw);
      playhead.advance(now,timeline.receivedSec);
      if(!canvas||!ctx||(previous===playhead.sec&&lastBins===timeline.binsWritten))return;
      previous=playhead.sec;lastBins=timeline.binsWritten;
      const start=previous-WINDOW_SEC;
      const w=canvas.width/dpr-46,h=canvas.height/dpr-55;
      if(w<=0||h<=0)return;
      ctx.setTransform(dpr,0,0,dpr,23*dpr,15*dpr);
      ctx.clearRect(-23,-15,w+46,h+55);
      ctx.beginPath();
      for(let i=0;i<=8;i++){const x=w*i/8;ctx.moveTo(x,0);ctx.lineTo(x,h)}
      for(let i=0;i<=5;i++){const y=h*i/5;ctx.moveTo(0,y);ctx.lineTo(w,y)}
      ctx.strokeStyle='#101910b0';ctx.lineWidth=2.2;ctx.stroke();
      ctx.strokeStyle='#7fa77bb0';ctx.lineWidth=1.2;ctx.stroke();
      ctx.fillStyle='#9dc397bf';ctx.font='11px Menlo';ctx.textAlign='right';
      ctx.fillText('0',w-5,14);ctx.fillText('−8s',29,h-6);
      ctx.save();
      ctx.beginPath();ctx.rect(-1,-2,w+2,h+4);ctx.clip();
      const mid=h/2;
      ctx.beginPath();ctx.moveTo(0,mid);ctx.lineTo(w,mid);
      ctx.shadowColor='#69ff35';ctx.shadowBlur=6*dpr;ctx.strokeStyle='#80fa66';ctx.lineWidth=1.6;ctx.stroke();
      const first=Math.max(0,lastBins-CAPACITY,Math.floor(start/BIN_SEC)-1);
      const last=Math.min(lastBins-1,Math.ceil(previous/BIN_SEC)+1);
      if(last>=first) {
        const [left,right]=timeline[signal];
        const envelope=new Path2D();
        const x=(i:number)=>((i+.5)*BIN_SEC-start)*w/WINDOW_SEC;
        const height=(v:number)=>Math.pow(Math.min(1,Math.max(0,v)),.67)*mid;
        envelope.moveTo(x(first),mid);
        for(let i=first;i<=last;i++)envelope.lineTo(x(i),mid-height(left[i%CAPACITY]));
        for(let i=last;i>=first;i--)envelope.lineTo(x(i),mid+height((channels===1?left:right)[i%CAPACITY]));
        envelope.closePath();
        ctx.lineJoin='round';ctx.shadowBlur=9*dpr;ctx.fillStyle='#76ff4950';ctx.fill(envelope);
        ctx.strokeStyle='#97ff76';ctx.lineWidth=1.2;ctx.shadowBlur=3*dpr;ctx.stroke(envelope);
        ctx.shadowBlur=0;ctx.strokeStyle='#b8ff8eaa';ctx.lineWidth=.6;
        ctx.translate(0,mid);
        for(const scale of [.3,.55,.78]){ctx.save();ctx.scale(1,scale);ctx.translate(0,-mid);ctx.stroke(envelope);ctx.restore()}
      }
      ctx.restore();
    }
    raf=requestAnimationFrame(draw);
    return ()=>{cancelAnimationFrame(raf);resize.disconnect()};
  },[display,signal,channels]);
  return <canvas ref={ref} className={styles.canvas}/>;
}

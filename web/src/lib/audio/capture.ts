// Microphone capture: opens the device at its native rate (a 16 kHz AudioContext can be silent on some setups),
// resamples to 16 kHz in an AudioWorklet using the same 3-tap + linear interpolation algorithm as the upstream demo,
// and emits 40 ms (640-sample) Float32Array chunks. Falls back to a ScriptProcessorNode where AudioWorklet is missing.

import { StreamResampler } from './resample';

const WORKLET_NAME = 'goftar-resampler';
const CHUNK = 640; // 40 ms @ 16 kHz

const WORKLET_SOURCE = `class P extends AudioWorkletProcessor{constructor(){super();this.r=sampleRate/16000;this.t=0;this.p=0;this.q=0;this.o=[]}
process(i){const c=i[0][0];if(!c)return true;const r=this.r,n=c.length,x=new Float32Array(n);
for(let j=0;j<n;j++){const a=j>0?c[j-1]:this.p,b=c[j],d=j+1<n?c[j+1]:c[j];x[j]=r>=2?(a+b+d)/3:b}
let t=this.t;while(t<n-1){const k=Math.floor(t),f=t-k,a=k<0?this.q:x[k];this.o.push(a+(x[k+1]-a)*f);t+=r}
this.t=t-n;this.p=c[n-1];this.q=x[n-1];
if(this.o.length>=640){const o=Float32Array.from(this.o);this.o=[];this.port.postMessage(o,[o.buffer])}return true}}
registerProcessor(${JSON.stringify(WORKLET_NAME)},P)`;

export interface MicCaptureOptions {
  /** Raw device input (echo cancellation / noise suppression / AGC off) — what TinyASR was trained on */
  raw: boolean;
  onChunk: (chunk: Float32Array) => void;
  onEnded?: () => void;
}

export class MicCapture {
  readonly stream: MediaStream;
  readonly sampleRate: number;
  private ctx: AudioContext;
  private source: MediaStreamAudioSourceNode;
  private node: AudioWorkletNode | null = null;
  private scriptNode: ScriptProcessorNode | null = null;
  private closed = false;
  private paused = false;

  private constructor(stream: MediaStream, ctx: AudioContext, source: MediaStreamAudioSourceNode, sampleRate: number) {
    this.stream = stream;
    this.ctx = ctx;
    this.source = source;
    this.sampleRate = sampleRate;
  }

  static supported(): boolean {
    return typeof navigator !== 'undefined' && !!navigator.mediaDevices?.getUserMedia && typeof AudioContext !== 'undefined';
  }

  static async open(opts: MicCaptureOptions): Promise<MicCapture> {
    if (!MicCapture.supported()) throw new Error('This browser does not expose microphone capture (getUserMedia).');
    const constraints: MediaStreamConstraints = {
      audio: opts.raw ? { echoCancellation: false, noiseSuppression: false, autoGainControl: false } : true,
      video: false,
    };
    const stream = await navigator.mediaDevices.getUserMedia(constraints);
    const ctx = new AudioContext();
    const source = ctx.createMediaStreamSource(stream);
    const cap = new MicCapture(stream, ctx, source, ctx.sampleRate);
    const emit = (chunk: Float32Array) => {
      if (!cap.closed && !cap.paused) opts.onChunk(chunk);
    };
    try {
      if (ctx.audioWorklet && typeof AudioWorkletNode !== 'undefined') {
        const url = URL.createObjectURL(new Blob([WORKLET_SOURCE], { type: 'text/javascript' }));
        try {
          await ctx.audioWorklet.addModule(url);
        } finally {
          setTimeout(() => URL.revokeObjectURL(url), 30_000);
        }
        const node = new AudioWorkletNode(ctx, WORKLET_NAME, { numberOfInputs: 1, numberOfOutputs: 0 });
        node.port.onmessage = (ev: MessageEvent<Float32Array>) => emit(ev.data);
        source.connect(node);
        cap.node = node;
      } else {
        cap.startScriptProcessor(emit);
      }
    } catch (err) {
      await cap.close();
      throw err;
    }
    if (ctx.state === 'suspended') await ctx.resume();
    // If the device disappears (unplugged headset), surface it to the caller.
    for (const track of stream.getAudioTracks()) {
      track.addEventListener('ended', () => {
        if (!cap.closed) opts.onEnded?.();
      });
    }
    return cap;
  }

  /** Fallback for browsers without AudioWorklet: ScriptProcessor + resampling on the main thread. */
  private startScriptProcessor(emit: (chunk: Float32Array) => void): void {
    const node = this.ctx.createScriptProcessor(4096, 1, 1);
    let carry: number[] = [];
    node.onaudioprocess = (ev) => {
      const input = ev.inputBuffer.getChannelData(0);
      const native: number[] = new Array(input.length);
      for (let i = 0; i < input.length; i++) native[i] = input[i];
      // Reuse the streaming resampler state machine.
      if (!this.resampler) this.resampler = new StreamResampler(this.sampleRate, 16_000);
      const out = this.resampler.push(Float32Array.from(native));
      if (out.length) {
        for (let i = 0; i < out.length; i++) carry.push(out[i]);
        while (carry.length >= CHUNK) {
          const chunk = Float32Array.from(carry.slice(0, CHUNK));
          carry = carry.slice(CHUNK);
          emit(chunk);
        }
      }
      // Keep the graph alive without audible feedback.
      ev.outputBuffer.getChannelData(0).fill(0);
    };
    this.source.connect(node);
    const gain = this.ctx.createGain();
    gain.gain.value = 0;
    node.connect(gain);
    gain.connect(this.ctx.destination);
    this.scriptNode = node;
  }
  private resampler: StreamResampler | null = null;

  /** Pause: stop delivering chunks and suspend the audio graph. */
  async pause(): Promise<void> {
    if (this.closed) return;
    this.paused = true;
    try {
      await this.ctx.suspend();
    } catch {
      /* ignore */
    }
  }

  async resume(): Promise<void> {
    if (this.closed) return;
    this.paused = false;
    try {
      await this.ctx.resume();
    } catch {
      /* ignore */
    }
  }

  get pausedState(): boolean {
    return this.paused;
  }

  get trackLabel(): string {
    return this.stream.getAudioTracks()[0]?.label || 'default microphone';
  }

  async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    try {
      if (this.node) {
        this.node.port.onmessage = null;
        this.node.disconnect();
      }
      if (this.scriptNode) {
        this.scriptNode.onaudioprocess = null;
        this.scriptNode.disconnect();
      }
      this.source.disconnect();
    } catch {
      /* ignore */
    }
    for (const t of this.stream.getTracks()) {
      try {
        t.stop();
      } catch {
        /* ignore */
      }
    }
    try {
      await this.ctx.close();
    } catch {
      /* ignore */
    }
  }
}

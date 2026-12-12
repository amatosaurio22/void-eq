// AudioWorkletProcessor que envuelve el motor de VOID EQ.
import { VoidDSP } from './dsp.js';

class VoidEQProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.dsp = new VoidDSP(sampleRate);
    this.frames = 0;
    this.port.onmessage = e => { if (e.data.hrtf) this.dsp.setHRTF(e.data.hrtf); else this.dsp.setParams(e.data); };
  }

  process(inputs, outputs) {
    const input = inputs[0], output = outputs[0];
    const outL = output[0], outR = output[1] ?? output[0];
    if (!input || input.length === 0) { outL.fill(0); outR.fill(0); return true; }
    const inL = input[0], inR = input[1] ?? input[0];
    this.dsp.process(inL, inR, outL, outR, outL.length);
    if ((this.frames += outL.length) >= 2048) {
      this.frames = 0;
      this.port.postMessage({ level: this.dsp.peakOut });
    }
    return true;
  }
}

registerProcessor('void-eq', VoidEQProcessor);

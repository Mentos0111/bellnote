import { speechRecognizer } from '@kit.CoreSpeechKit';
import { audio } from '@kit.AudioKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';

/**
 * 「语音说一条」：HarmonyOS Core Speech Kit 的离线语音识别（zh-CN，online:1）+ AudioKit 麦克风 PCM。
 * 对照 Android MainActivity.startVoiceInput（系统 RecognizerIntent）：都是拿到一句识别文字后走 submitQuick。
 * speechRecognizer 本身只吃 writeAudio 的 PCM（16k / 单声道 / 16bit），麦克风采集由 AudioCapturer 负责，
 * 所以需要 ohos.permission.MICROPHONE（user_grant，见 module.json5）。不联网；引擎/模型由系统提供。
 */

export async function ensureMicAccess(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    const mgr = abilityAccessCtrl.createAtManager();
    const perms: Permissions[] = ['ohos.permission.MICROPHONE'];
    const result = await mgr.requestPermissionsFromUser(ctx, perms);
    if (result.authResults.length < 1) {
      return false;
    }
    return result.authResults[0] === 0;
  } catch (e) {
    return false;
  }
}

class VoiceListener implements speechRecognizer.RecognitionListener {
  private owner: VoiceSession;

  constructor(owner: VoiceSession) {
    this.owner = owner;
  }

  onStart(sessionId: string, eventMessage: string): void {
    this.owner.handleStart(sessionId, eventMessage);
  }

  onEvent(sessionId: string, eventCode: number, eventMessage: string): void {
    this.owner.handleEvent(eventCode, eventMessage);
  }

  onResult(sessionId: string, result: speechRecognizer.SpeechRecognitionResult): void {
    this.owner.handleResult(result);
  }

  onComplete(sessionId: string, eventMessage: string): void {
    this.owner.handleComplete(eventMessage);
  }

  onError(sessionId: string, errorCode: number, errorMessage: string): void {
    this.owner.handleError(errorCode, errorMessage);
  }
}

export class VoiceSession {
  onPartial: (text: string) => void = () => {
  };
  onStatus: (text: string) => void = () => {
  };
  onFinal: (text: string) => void = () => {
  };
  onError: (text: string) => void = () => {
  };
  private engine: speechRecognizer.SpeechRecognitionEngine | null = null;
  private capturer: audio.AudioCapturer | null = null;
  private sessionId: string = 'bellnotevoice' + Date.now().toString();
  private listening: boolean = false;
  private finishing: boolean = false;
  private finalText: string = '';
  private readyResolve: ((ok: boolean) => void) | null = null;
  private startedAt: number = 0;

  /** 开始听：createEngine(zh-CN, offline) → setListener → startListening → AudioCapturer 读 640B/20ms → writeAudio。 */
  async start(): Promise<void> {
    if (this.engine !== null) {
      return;
    }
    this.finalText = '';
    this.finishing = false;
    try {
      const params: speechRecognizer.CreateEngineParams = { language: 'zh-CN', online: 1 };
      this.engine = await speechRecognizer.createEngine(params);
      this.engine.setListener(new VoiceListener(this));
    } catch (e) {
      this.engine = null;
      throw e as Error;
    }
    try {
      const streamInfo: audio.AudioStreamInfo = {
        samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
      };
      const capturerInfo: audio.AudioCapturerInfo = {
        source: audio.SourceType.SOURCE_TYPE_MIC,
        capturerFlags: 0
      };
      const options: audio.AudioCapturerOptions = { streamInfo: streamInfo, capturerInfo: capturerInfo };
      this.capturer = await audio.createAudioCapturer(options);
    } catch (e) {
      await this.cleanup();
      throw e as Error;
    }
    const ready = new Promise<boolean>((resolve) => {
      this.readyResolve = resolve;
    });
    try {
      const startParams: speechRecognizer.StartParams = {
        sessionId: this.sessionId,
        audioInfo: { audioType: 'pcm', sampleRate: 16000, soundChannel: 1, sampleBit: 16 }
      };
      this.engine.startListening(startParams);
      await this.capturer.start();
    } catch (e) {
      await this.cleanup();
      throw e as Error;
    }
    this.startedAt = Date.now();
    // 等 onStart（startListening success），最多 5 秒；等不到按启动失败处理
    const ok = await Promise.race([ready, new Promise<boolean>((resolve) => {
      setTimeout(() => {
        resolve(false);
      }, 5000);
    })]);
    if (!ok || this.engine === null) {
      await this.cleanup();
      throw new Error('语音识别启动超时');
    }
    this.listening = true;
    this.onStatus('正在听…');
    this.readLoop();
  }

  private async readLoop(): Promise<void> {
    while (this.listening && this.capturer !== null && this.engine !== null) {
      try {
        const buf: ArrayBuffer = await this.capturer.read(640, true);
        if (!this.listening || this.engine === null) {
          break;
        }
        this.engine.writeAudio(this.sessionId, new Uint8Array(buf));
      } catch (e) {
        if (this.listening) {
          this.listening = false;
          const err = e as Error;
          const msg = err.message !== undefined ? err.message : '';
          this.onError('语音识别失败：' + msg);
          this.cleanup();
        }
        break;
      }
    }
  }

  /** 再点一下：停止采集 → engine.finish → 等 onComplete 的最终文字。 */
  async stop(): Promise<void> {
    if (this.engine === null || this.finishing) {
      return;
    }
    this.finishing = true;
    this.listening = false;
    const cap = this.capturer;
    this.capturer = null;
    if (cap !== null) {
      try {
        await cap.stop();
      } catch (e) {
        // ignore
      }
      try {
        await cap.release();
      } catch (e2) {
        // ignore
      }
    }
    try {
      this.engine.finish(this.sessionId);
    } catch (e3) {
      this.onError('语音识别结束失败');
      await this.cleanup();
    }
  }

  /** 离开页面/取消：cancel + 释放。 */
  async cancel(): Promise<void> {
    this.listening = false;
    this.finishing = true;
    const eng = this.engine;
    if (eng !== null) {
      try {
        eng.cancel(this.sessionId);
      } catch (e) {
        // ignore
      }
    }
    await this.cleanup();
  }

  public handleStart(sessionId: string, eventMessage: string): void {
    if (this.readyResolve !== null) {
      this.readyResolve(true);
      this.readyResolve = null;
    }
  }

  public handleEvent(eventCode: number, eventMessage: string): void {
    // eventCode 1=speech started, 3=speech stopped；页面用 onPartial 显示结果即可
  }

  public handleResult(result: speechRecognizer.SpeechRecognitionResult): void {
    const text = result.result === undefined || result.result === null ? '' : result.result;
    if (text.trim().length > 0) {
      this.onPartial(text);
    }
    if (result.isFinal) {
      this.finalText = text;
    }
  }

  public handleComplete(eventMessage: string): void {
    this.listening = false;
    const text = this.finalText.trim();
    this.cleanup();
    if (text.length > 0) {
      this.onFinal(text);
    } else {
      this.onError('没听清，再说一次');
    }
  }

  public handleError(errorCode: number, errorMessage: string): void {
    this.listening = false;
    this.cleanup();
    this.onError('语音识别失败：' + (errorMessage.length > 0 ? errorMessage : '错误 ' + errorCode));
  }

  private async cleanup(): Promise<void> {
    this.listening = false;
    this.readyResolve = null;
    const cap = this.capturer;
    this.capturer = null;
    if (cap !== null) {
      try {
        await cap.stop();
      } catch (e) {
        // ignore
      }
      try {
        await cap.release();
      } catch (e2) {
        // ignore
      }
    }
    const eng = this.engine;
    this.engine = null;
    if (eng !== null) {
      try {
        eng.shutdown();
      } catch (e3) {
        // ignore
      }
    }
  }
}

import { image } from '@kit.ImageKit';
import { textRecognition } from '@kit.CoreVisionKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

/** 本机 OCR（HarmonyOS Core Vision Kit 文本识别）与图片转 JPEG base64 的工具。 */

export class OcrResult {
  ok: boolean = false;
  text: string = '';
  /** 失败时以「OCR 失败：」开头（对齐 Android OfflineOcr）。 */
  error: string = '';
  millis: number = 0;
}

export class JpegResult {
  ok: boolean = false;
  base64: string = '';
  error: string = '';
  kb: number = 0;
}

async function openPixelMap(uri: string, maxSide: number): Promise<image.PixelMap> {
  const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  let source: image.ImageSource | null = null;
  try {
    source = image.createImageSource(file.fd);
    const info = await source.getImageInfo();
    const w = info.size.width;
    const h = info.size.height;
    const longest = Math.max(w, h);
    const scale = longest > maxSide ? maxSide / longest : 1;
    const opts: image.DecodingOptions = {
      desiredSize: { width: Math.max(1, Math.round(w * scale)), height: Math.max(1, Math.round(h * scale)) },
      editable: false,
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    };
    return await source.createPixelMap(opts);
  } finally {
    if (source !== null) {
      try {
        await source.release();
      } catch (e) {
        // ignore
      }
    }
    try {
      fs.closeSync(file);
    } catch (e2) {
      // ignore
    }
  }
}

/** Core Vision Kit 文本识别：图片 URI → 识别文字；无需联网。 */
export async function recognizeLocalOcr(uri: string): Promise<OcrResult> {
  const out = new OcrResult();
  const started = Date.now();
  let pixelMap: image.PixelMap | null = null;
  try {
    pixelMap = await openPixelMap(uri, 1600);
    try {
      await textRecognition.init();
    } catch (eInit) {
      // 某些旧版本没有 init；直接走 recognizeText 也有许可（文档说 init 先调，失败再按原错误报）
    }
    const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
    const result = await textRecognition.recognizeText(visionInfo, { isDirectionDetectionSupported: true });
    out.text = result.value === undefined || result.value === null ? '' : result.value;
    out.ok = true;
    out.millis = Date.now() - started;
    return out;
  } catch (e) {
    const err = e as Error;
    const name = err.name !== undefined && err.name.length > 0 ? err.name : 'Error';
    const msg = err.message !== undefined ? err.message : '';
    out.error = 'OCR 失败：' + name + ' ' + msg;
    out.millis = Date.now() - started;
    return out;
  } finally {
    if (pixelMap !== null) {
      try {
        await pixelMap.release();
      } catch (e2) {
        // ignore
      }
    }
    try {
      await textRecognition.release();
    } catch (e3) {
      // ignore
    }
  }
}

/** 压缩为 JPEG（长边 maxSide、质量 85）再 base64；失败返回 error。 */
export async function loadJpegBase64(uri: string, maxSide: number): Promise<JpegResult> {
  const out = new JpegResult();
  let pixelMap: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    pixelMap = await openPixelMap(uri, maxSide);
    packer = image.createImagePacker();
    const opts: image.PackingOption = { format: 'image/jpeg', quality: 85 };
    const data = await packer.packToData(pixelMap, opts);
    const helper = new util.Base64Helper();
    out.base64 = helper.encodeToStringSync(new Uint8Array(data));
    out.kb = Math.floor(out.base64.length * 3 / 4 / 1024);
    out.ok = true;
    return out;
  } catch (e) {
    const err = e as Error;
    out.error = err.message !== undefined && err.message.length > 0 ? err.message : '图片压缩失败';
    return out;
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (e2) {
        // ignore
      }
    }
    if (pixelMap !== null) {
      try {
        await pixelMap.release();
      } catch (e3) {
        // ignore
      }
    }
  }
}

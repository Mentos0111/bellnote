import { http } from '@kit.NetworkKit';
import {
  checkBaseUrl, modelsEndpoint, inspectCloudModel, parseModelIds, CloudModelInfo
} from './AiSettings';

/** CloudModels.list 的结果。 */
export class CloudListResult {
  ok: boolean = false;
  models: CloudModelInfo[] = [];
  error: string = '';
}

/**
 * 对齐 Android CloudModels.list：GET {base}/models（Authorization: Bearer <key>，
 * connectTimeout 15s / readTimeout 30s），401/403/404/其他状态码按原版文案。
 * 只用于「读取模型列表」，不包含任何识别调用。
 */
export async function listCloudModels(baseUrl: string, apiKey: string): Promise<CloudListResult> {
  const result = new CloudListResult();
  if (apiKey.trim().length === 0) {
    result.error = '还没填 API Key';
    return result;
  }
  const ep = checkBaseUrl(baseUrl);
  if (!ep.ok) {
    result.error = ep.reason.length > 0 ? ep.reason : '云服务地址不合法';
    return result;
  }
  const url = modelsEndpoint(ep.normalized);
  let req: http.HttpRequest | null = null;
  try {
    req = http.createHttp();
    const resp = await req.request(url, {
      method: http.RequestMethod.GET,
      connectTimeout: 15000,
      readTimeout: 30000,
      header: {
        'Authorization': 'Bearer ' + apiKey,
        'Accept': 'application/json'
      },
      expectDataType: http.HttpDataType.STRING
    });
    const code = resp.responseCode;
    const raw = resp.result as string;
    const body = raw === undefined || raw === null ? '' : raw;
    if (code < 200 || code > 299) {
      let hint = body.substring(0, 200);
      if (code === 401 || code === 403) {
        hint = 'Key 不对或没有权限';
      } else if (code === 404) {
        hint = '这个地址没有 /models 接口';
      }
      result.error = '读不到模型列表（' + code + '）：' + hint;
      return result;
    }
    const ids = parseModelIds(body);
    if (ids.length === 0) {
      result.error = '列表是空的，可能这个服务不支持 /models，直接手填模型名吧';
      return result;
    }
    const models: CloudModelInfo[] = [];
    for (let i = 0; i < ids.length; i++) {
      models.push(inspectCloudModel(ids[i]));
    }
    // sortedByDescending { it.vision }
    models.sort((a: CloudModelInfo, b: CloudModelInfo): number => {
      if (a.vision === b.vision) {
        return 0;
      }
      return a.vision ? -1 : 1;
    });
    result.models = models;
    result.ok = true;
    return result;
  } catch (e) {
    const err = e as Error;
    const name = err.name !== undefined && err.name.length > 0 ? err.name : 'Error';
    const msg = err.message !== undefined ? err.message : '';
    result.error = ('连不上：' + name + ' ' + msg).trim();
    return result;
  } finally {
    if (req !== null) {
      try {
        await req.destroy();
      } catch (e2) {
        // ignore
      }
    }
  }
}

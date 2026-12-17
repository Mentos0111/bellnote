/**
 * 跨设备同步 · 离线同步包 / 联网密文的认证加密（ArkTS 移植自 Android 3.22.0 SyncCrypto.kt）。
 *
 * 文件布局（大端，与 Android 逐字节一致）：
 *   [0..7]   "BNSYNC01"；[8] 版本=1；[9] 标志=0；[10..21] 12 字节 nonce；[22..25] 密文长度（含 16 字节 tag）
 *   [26..]   AES-256-GCM 密文（明文 = 原始 deflate 压缩后的快照）
 * 头部 26 字节整体作为 GCM 的 AAD。文件钥匙 = HKDF-SHA256(主钥匙, salt="bellnote-sync-v1", info="bnsync/v1/file-key")。
 *
 * 压缩：本机加密时写「stored（不压缩）块」的合法 raw deflate（任何标准 inflate 都能读）；
 * 解密时自己实现 RFC 1951 inflate（支持 stored / 固定 Huffman / 动态 Huffman）。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import {
  MAX_COMPRESSED_BYTES, MAX_PACKAGE_BYTES, MAX_SNAPSHOT_BYTES, SyncFormatException, bytesEqual, concatBytes,
  newRandomBytes, numberToBytesBE, utf8Bytes
} from './SyncModels';

const FILE_MAGIC = 'BNSYNC01';
export const CRYPTO_FORMAT_VERSION = 1;
const KEY_BYTES = 32;
const NONCE_BYTES = 12;
const TAG_BYTES = 16;
const SALT = 'bellnote-sync-v1';
const INFO_FILE_KEY = 'bnsync/v1/file-key';

export async function deriveKey(master: Uint8Array, salt: Uint8Array, info: Uint8Array, length: number): Promise<Uint8Array> {
  const kdf = cryptoFramework.createKdf('HKDF|SHA256|EXTRACT_AND_EXPAND');
  const spec: cryptoFramework.HKDFSpec = {
    algName: 'HKDF',
    key: master,
    salt: salt,
    info: info,
    keySize: length
  };
  const secret = kdf.generateSecretSync(spec);
  return secret.data;
}

export async function deriveFileKey(master: Uint8Array): Promise<Uint8Array> {
  if (master.length !== KEY_BYTES) {
    throw new SyncFormatException('bad-key');
  }
  return await deriveKey(master, utf8Bytes(SALT), utf8Bytes(INFO_FILE_KEY), KEY_BYTES);
}

async function aesGcmSeal(key: Uint8Array, nonce: Uint8Array, aad: Uint8Array,
  plain: Uint8Array): Promise<Uint8Array> {
  const gen = cryptoFramework.createSymKeyGenerator('AES256');
  const symKey = gen.convertKeySync({ data: key });
  const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
  const params: cryptoFramework.GcmParamsSpec = {
    algName: 'GcmParamsSpec',
    iv: { data: nonce },
    aad: { data: aad },
    authTag: { data: new Uint8Array(16) }
  };
  cipher.initSync(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, params);
  const out = cipher.doFinalSync({ data: plain });
  return out.data;
}

async function aesGcmOpen(key: Uint8Array, nonce: Uint8Array, aad: Uint8Array, tag: Uint8Array,
  ciphertext: Uint8Array): Promise<Uint8Array> {
  const gen = cryptoFramework.createSymKeyGenerator('AES256');
  const symKey = gen.convertKeySync({ data: key });
  const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
  const params: cryptoFramework.GcmParamsSpec = {
    algName: 'GcmParamsSpec',
    iv: { data: nonce },
    aad: { data: aad },
    authTag: { data: tag }
  };
  cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, params);
  const out = cipher.doFinalSync({ data: ciphertext });
  return out.data;
}

export async function encryptPackage(snapshot: Uint8Array, masterKey: Uint8Array): Promise<Uint8Array> {
  if (masterKey.length !== KEY_BYTES) {
    throw new SyncFormatException('bad-key');
  }
  if (snapshot.length === 0) {
    throw new SyncFormatException('empty-snapshot');
  }
  if (snapshot.length > MAX_SNAPSHOT_BYTES) {
    throw new SyncFormatException('too-large');
  }
  const compressed = deflateStored(snapshot);
  if (compressed.length > MAX_COMPRESSED_BYTES) {
    throw new SyncFormatException('too-large');
  }
  const fileKey = await deriveFileKey(masterKey);
  const nonce = newRandomBytes(NONCE_BYTES);
  const cipherLen = compressed.length + TAG_BYTES;
  if (26 + cipherLen > MAX_PACKAGE_BYTES) {
    throw new SyncFormatException('too-large');
  }
  const header = new Uint8Array(26);
  header.set(utf8Bytes(FILE_MAGIC), 0);
  header[8] = CRYPTO_FORMAT_VERSION;
  header[9] = 0;
  header.set(nonce, 10);
  header.set(numberToBytesBE(cipherLen, 4), 22);
  const sealed = await aesGcmSeal(fileKey, nonce, header, compressed);
  if (sealed.length !== cipherLen) {
    throw new SyncFormatException('encrypt-failed');
  }
  return concatBytes([header, sealed]);
}

export async function decryptPackage(packageBytes: Uint8Array, masterKey: Uint8Array): Promise<Uint8Array> {
  if (masterKey.length !== KEY_BYTES) {
    throw new SyncFormatException('bad-key');
  }
  if (packageBytes.length < 26) {
    throw new SyncFormatException('truncated');
  }
  if (packageBytes.length > MAX_PACKAGE_BYTES) {
    throw new SyncFormatException('too-large');
  }
  if (!bytesEqual(packageBytes.slice(0, 8), utf8Bytes(FILE_MAGIC))) {
    throw new SyncFormatException('bad-magic');
  }
  if (packageBytes[8] !== CRYPTO_FORMAT_VERSION) {
    throw new SyncFormatException('bad-version');
  }
  if (packageBytes[9] !== 0) {
    throw new SyncFormatException('bad-header');
  }
  const header = packageBytes.slice(0, 26);
  const nonce = packageBytes.slice(10, 22);
  const cipherLen = ((packageBytes[22] & 0xff) * 16777216) + ((packageBytes[23] & 0xff) << 16) +
    ((packageBytes[24] & 0xff) << 8) + (packageBytes[25] & 0xff);
  if (cipherLen < TAG_BYTES) {
    throw new SyncFormatException('bad-length');
  }
  if (26 + cipherLen !== packageBytes.length) {
    throw new SyncFormatException('truncated');
  }
  if (cipherLen - TAG_BYTES > MAX_COMPRESSED_BYTES) {
    throw new SyncFormatException('too-large');
  }
  const body = packageBytes.slice(26);
  const ciphertext = body.slice(0, body.length - TAG_BYTES);
  const tag = body.slice(body.length - TAG_BYTES);
  const fileKey = await deriveFileKey(masterKey);
  let plain: Uint8Array;
  try {
    plain = await aesGcmOpen(fileKey, nonce, header, tag, ciphertext);
  } catch (e) {
    throw new SyncFormatException('bad-key-or-tampered');
  }
  const snapshot = inflateRaw(plain);
  if (snapshot.length > MAX_SNAPSHOT_BYTES) {
    throw new SyncFormatException('too-large');
  }
  return snapshot;
}

// ---------------- raw deflate：stored 块编码（合法、可被标准 inflate 读） ----------------

export function deflateStored(raw: Uint8Array): Uint8Array {
  const parts: Uint8Array[] = [];
  if (raw.length === 0) {
    const block = new Uint8Array(5);
    block[0] = 1; // BFINAL=1, BTYPE=00
    block[1] = 0;
    block[2] = 0;
    block[3] = 0xff;
    block[4] = 0xff;
    parts.push(block);
    return concatBytes(parts);
  }
  let pos = 0;
  while (pos < raw.length) {
    const len = Math.min(65535, raw.length - pos);
    const last = pos + len >= raw.length;
    const head = new Uint8Array(5);
    head[0] = last ? 1 : 0;
    head[1] = len & 0xff;
    head[2] = (len >>> 8) & 0xff;
    head[3] = (~len) & 0xff;
    head[4] = ((~len) >>> 8) & 0xff;
    parts.push(head);
    parts.push(raw.slice(pos, pos + len));
    pos += len;
  }
  return concatBytes(parts);
}

// ---------------- RFC 1951 inflate ----------------

class BitReader {
  data: Uint8Array;
  pos: number = 0;
  bitBuf: number = 0;
  bitCnt: number = 0;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  bits(n: number): number {
    while (this.bitCnt < n) {
      if (this.pos >= this.data.length) {
        throw new SyncFormatException('corrupt-compressed');
      }
      this.bitBuf |= (this.data[this.pos] & 0xff) << this.bitCnt;
      this.pos++;
      this.bitCnt += 8;
    }
    const v = this.bitBuf & ((1 << n) - 1);
    this.bitBuf = this.bitBuf >>> n;
    this.bitCnt -= n;
    return v;
  }

  alignToByte(): void {
    this.bitBuf = 0;
    this.bitCnt = 0;
  }

  read16(): number {
    if (this.pos + 2 > this.data.length) {
      throw new SyncFormatException('corrupt-compressed');
    }
    const v = (this.data[this.pos] & 0xff) | ((this.data[this.pos + 1] & 0xff) << 8);
    this.pos += 2;
    return v;
  }

  readByte(): number {
    if (this.pos >= this.data.length) {
      throw new SyncFormatException('corrupt-compressed');
    }
    return this.data[this.pos++] & 0xff;
  }
}

class Huffman {
  counts: number[] = new Array<number>(16).fill(0);
  symbols: number[] = [];

  constructor(lengths: number[]) {
    for (let i = 0; i < lengths.length; i++) {
      const l = lengths[i];
      if (l < 0 || l > 15) {
        throw new SyncFormatException('corrupt-compressed');
      }
      this.counts[l]++;
    }
    this.counts[0] = 0;
    const offs: number[] = new Array<number>(16).fill(0);
    let total = 0;
    for (let l = 1; l <= 15; l++) {
      offs[l] = total;
      total += this.counts[l];
    }
    this.symbols = new Array<number>(total).fill(0);
    for (let sym = 0; sym < lengths.length; sym++) {
      const l = lengths[sym];
      if (l !== 0) {
        this.symbols[offs[l]] = sym;
        offs[l]++;
      }
    }
  }

  decode(br: BitReader): number {
    let code = 0;
    let first = 0;
    let index = 0;
    for (let len = 1; len <= 15; len++) {
      code |= br.bits(1);
      const count = this.counts[len];
      if (code - first < count) {
        return this.symbols[index + (code - first)];
      }
      index += count;
      first = (first + count) << 1;
      code <<= 1;
    }
    throw new SyncFormatException('corrupt-compressed');
  }
}

const LEN_BASE: number[] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99,
  115, 131, 163, 195, 227, 258];
const LEN_EXTRA: number[] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
const DIST_BASE: number[] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
  2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577];
const DIST_EXTRA: number[] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12,
  13, 13];
const CL_ORDER: number[] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

function fixedLiterals(): Huffman {
  const lengths: number[] = new Array<number>(288).fill(0);
  for (let i = 0; i < 288; i++) {
    if (i < 144) {
      lengths[i] = 8;
    } else if (i < 256) {
      lengths[i] = 9;
    } else if (i < 280) {
      lengths[i] = 7;
    } else {
      lengths[i] = 8;
    }
  }
  return new Huffman(lengths);
}

function fixedDistances(): Huffman {
  const lengths: number[] = new Array<number>(32).fill(5);
  return new Huffman(lengths);
}

export function inflateRaw(data: Uint8Array): Uint8Array {
  const br = new BitReader(data);
  const out: number[] = [];
  let last = 0;
  let fixedLit: Huffman | null = null;
  let fixedDist: Huffman | null = null;
  while (last === 0) {
    last = br.bits(1);
    const type = br.bits(2);
    if (type === 0) {
      br.alignToByte();
      const len = br.read16();
      const nlen = br.read16();
      if ((len ^ 0xffff) !== nlen) {
        throw new SyncFormatException('corrupt-compressed');
      }
      for (let i = 0; i < len; i++) {
        out.push(br.readByte());
      }
      if (out.length > MAX_SNAPSHOT_BYTES) {
        throw new SyncFormatException('too-large');
      }
      continue;
    }
    let lit: Huffman;
    let dist: Huffman;
    if (type === 1) {
      if (fixedLit === null) {
        fixedLit = fixedLiterals();
        fixedDist = fixedDistances();
      }
      lit = fixedLit;
      dist = fixedDist as Huffman;
    } else if (type === 2) {
      const hlit = br.bits(5) + 257;
      const hdist = br.bits(5) + 1;
      const hclen = br.bits(4) + 4;
      if (hlit > 286 || hdist > 30) {
        throw new SyncFormatException('corrupt-compressed');
      }
      const clLens: number[] = new Array<number>(19).fill(0);
      for (let i = 0; i < hclen; i++) {
        clLens[CL_ORDER[i]] = br.bits(3);
      }
      const clHuff = new Huffman(clLens);
      const lens: number[] = [];
      const totalLens = hlit + hdist;
      while (lens.length < totalLens) {
        const sym = clHuff.decode(br);
        if (sym < 16) {
          lens.push(sym);
        } else if (sym === 16) {
          if (lens.length === 0) {
            throw new SyncFormatException('corrupt-compressed');
          }
          const prev = lens[lens.length - 1];
          const rep = br.bits(2) + 3;
          for (let i = 0; i < rep; i++) {
            lens.push(prev);
          }
        } else if (sym === 17) {
          const rep = br.bits(3) + 3;
          for (let i = 0; i < rep; i++) {
            lens.push(0);
          }
        } else if (sym === 18) {
          const rep = br.bits(7) + 11;
          for (let i = 0; i < rep; i++) {
            lens.push(0);
          }
        } else {
          throw new SyncFormatException('corrupt-compressed');
        }
      }
      if (lens.length !== totalLens) {
        throw new SyncFormatException('corrupt-compressed');
      }
      if (lens[256] === 0) {
        throw new SyncFormatException('corrupt-compressed');
      }
      lit = new Huffman(lens.slice(0, hlit));
      dist = new Huffman(lens.slice(hlit));
    } else {
      throw new SyncFormatException('corrupt-compressed');
    }

    while (true) {
      const sym = lit.decode(br);
      if (sym < 256) {
        out.push(sym);
      } else if (sym === 256) {
        break;
      } else {
        const lc = sym - 257;
        if (lc < 0 || lc >= LEN_BASE.length) {
          throw new SyncFormatException('corrupt-compressed');
        }
        const len = LEN_BASE[lc] + (LEN_EXTRA[lc] > 0 ? br.bits(LEN_EXTRA[lc]) : 0);
        const dc = dist.decode(br);
        if (dc < 0 || dc >= DIST_BASE.length) {
          throw new SyncFormatException('corrupt-compressed');
        }
        const d = DIST_BASE[dc] + (DIST_EXTRA[dc] > 0 ? br.bits(DIST_EXTRA[dc]) : 0);
        if (d <= 0 || d > out.length) {
          throw new SyncFormatException('corrupt-compressed');
        }
        for (let i = 0; i < len; i++) {
          out.push(out[out.length - d]);
        }
      }
      if (out.length > MAX_SNAPSHOT_BYTES) {
        throw new SyncFormatException('too-large');
      }
    }
  }
  // 最后一个字节里没用到的填充位是正常的；之后还有整字节 = 尾部多余数据。
  if (br.pos !== data.length) {
    throw new SyncFormatException('trailing-bytes');
  }
  return new Uint8Array(out);
}

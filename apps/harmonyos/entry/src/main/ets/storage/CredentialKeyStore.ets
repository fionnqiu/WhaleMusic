import { asset } from '@kit.AssetStoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';

const DOMAIN = 0x0026;
const KEY_ALIAS = 'whalemusic_user_vars_aes256_v1';

/**
 * 使用 HarmonyOS Asset Store Kit 硬件级安全存储管理平台 Cookie 加密主密钥（32 字节 hex）。
 * 若在特殊受限模拟器中 Asset Store 不可用，则安全降级至应用沙箱私有密钥文件，不阻断主流程。
 */
export class CredentialKeyStore {
  private static cachedKeyHex: string | null = null;

  private static stringToBytes(str: string): Uint8Array {
    const encoder = util.TextEncoder.create('utf-8');
    return encoder.encodeInto(str);
  }

  private static bytesToString(bytes: Uint8Array): string {
    const decoder = util.TextDecoder.create('utf-8');
    return decoder.decodeToString(bytes);
  }

  private static generateRandomKeyHex(): string {
    const bytes = new Uint8Array(32);
    try {
      const rand = cryptoFramework.createRandom();
      const blob = rand.generateRandomSync(32);
      bytes.set(blob.data);
    } catch (_err) {
      for (let i = 0; i < 32; i++) {
        bytes[i] = Math.floor(Math.random() * 256);
      }
    }
    let hex = '';
    for (let i = 0; i < bytes.length; i++) {
      hex += bytes[i].toString(16).padStart(2, '0');
    }
    return hex;
  }

  static async getOrCreateSecretKeyHex(filesDir: string): Promise<string> {
    if (CredentialKeyStore.cachedKeyHex !== null && CredentialKeyStore.cachedKeyHex.length === 64) {
      return CredentialKeyStore.cachedKeyHex;
    }

    // 1. 优先从系统 Asset Store 读取持久化主密钥
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, CredentialKeyStore.stringToBytes(KEY_ALIAS));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const res: Array<asset.AssetMap> = await asset.query(query);
      if (res.length > 0) {
        const secret = res[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
        if (secret !== undefined) {
          const decoded = CredentialKeyStore.bytesToString(secret).trim();
          if (decoded.length === 64) {
            CredentialKeyStore.cachedKeyHex = decoded;
            return decoded;
          }
        }
      }
    } catch (err) {
      hilog.info(DOMAIN, 'WhaleKeyStore', 'Asset query miss or unavailable: %{public}s', JSON.stringify(err));
    }

    // 2. 生成新密钥并写入 Asset Store
    const newKeyHex = CredentialKeyStore.generateRandomKeyHex();
    try {
      const attr: asset.AssetMap = new Map();
      attr.set(asset.Tag.SECRET, CredentialKeyStore.stringToBytes(newKeyHex));
      attr.set(asset.Tag.ALIAS, CredentialKeyStore.stringToBytes(KEY_ALIAS));
      attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attr.set(asset.Tag.IS_PERSISTENT, true);
      await asset.add(attr);
      CredentialKeyStore.cachedKeyHex = newKeyHex;
      return newKeyHex;
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleKeyStore', 'Asset add fallback to sandbox key: %{public}s', JSON.stringify(err));
    }

    // 3. 沙箱兜底（仅当 Asset Store 在特定调试环境不可用时启用）
    const fallbackPath = `${filesDir}/.wm_keystore.hex`;
    try {
      const existing = (await fileIo.readText(fallbackPath)).trim();
      if (existing.length === 64) {
        CredentialKeyStore.cachedKeyHex = existing;
        return existing;
      }
    } catch (_readErr) {
      // Create fallback key file below.
    }
    let f: fileIo.File | null = null;
    try {
      f = await fileIo.open(fallbackPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      await fileIo.write(f.fd, newKeyHex);
    } catch (_writeErr) {
      // Return in-memory key if disk write also fails.
    } finally {
      if (f !== null) {
        try {
          await fileIo.close(f.fd);
        } catch (_closeErr) {
          // Ignore.
        }
      }
    }
    CredentialKeyStore.cachedKeyHex = newKeyHex;
    return newKeyHex;
  }
}

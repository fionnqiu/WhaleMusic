import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0026;
const AUDIO_EXTS: string[] = [
  'mp3', 'flac', 'm4a', 'mp4', 'ogg', 'opus', 'wav', 'aac', 'alac', 'aiff', 'wma', 'ape'
];

export interface FolderStageResult {
  localDir: string;
  matchedCount: number;
}

/**
 * Wraps `@kit.CoreFileKit` (`AudioViewPicker`, `DocumentViewPicker`, `fileUri`, and `fileIo`)
 * to bridge user-selected media, phone folders, plugin JS files, and `.whalebkp` archives
 * into app-accessible sandbox paths for `whale_core`.
 */
export class HarmonyFilePicker {
  static ensureSandboxDir(baseFilesDir: string, subDir: string): string {
    const dir = `${baseFilesDir}/${subDir}`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (_err) {
      try {
        fileIo.mkdirSync(dir, true);
      } catch (_nested) {
        // Directory may already exist.
      }
    }
    return dir;
  }

  private static hasSupportedAudioExt(filename: string): boolean {
    const dot = filename.lastIndexOf('.');
    if (dot < 0 || dot + 1 >= filename.length) {
      return false;
    }
    const ext = filename.substring(dot + 1).toLowerCase();
    return AUDIO_EXTS.indexOf(ext) !== -1;
  }

  private static inferAudioExtFromUri(uri: string): string {
    try {
      const f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      try {
        const buf = new ArrayBuffer(16);
        const n = fileIo.readSync(f.fd, buf, { offset: 0, length: 16 });
        if (n >= 4) {
          const b = new Uint8Array(buf, 0, n);
          if (b[0] === 0x66 && b[1] === 0x4C && b[2] === 0x61 && b[3] === 0x43) {
            return '.flac';
          }
          if (b[0] === 0x4F && b[1] === 0x67 && b[2] === 0x67 && b[3] === 0x53) {
            return '.ogg';
          }
          if (b[0] === 0x52 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x46) {
            return '.wav';
          }
          if (n >= 8 && b[4] === 0x66 && b[5] === 0x74 && b[6] === 0x79 && b[7] === 0x70) {
            return '.m4a';
          }
          if (b[0] === 0x49 && b[1] === 0x44 && b[2] === 0x33) {
            return '.mp3';
          }
        }
      } finally {
        fileIo.closeSync(f.fd);
      }
    } catch (_err) {
      // Ignore header probe failures.
    }
    return '.mp3';
  }

  private static resolveAudioTargetName(uri: string, index: number): string {
    let name = '';
    try {
      name = new fileUri.FileUri(uri).name;
    } catch (_err) {
      // Fall back to URI string parsing.
    }
    if (!name || name.trim().length === 0) {
      name = HarmonyFilePicker.extractFileName(uri, `track_${Date.now()}_${index}`);
    }
    if (!HarmonyFilePicker.hasSupportedAudioExt(name)) {
      name = `${name}${HarmonyFilePicker.inferAudioExtFromUri(uri)}`;
    }
    return name;
  }

  /**
   * Opens system folder picker (`DocumentViewPicker` FOLDER mode), recursively discovers
   * all audio files in the chosen phone directory, stages them into `<filesDir>/LocalMusic/`,
   * and returns the sandbox directory for `whale_core.scanLocalDirectory`.
   */
  static async scanPhoneFolderAndStageAudio(
    context: common.UIAbilityContext | undefined,
    filesDir: string
  ): Promise<FolderStageResult | null> {
    if (context === undefined) {
      throw new Error('应用上下文尚未就绪');
    }
    const docPicker = new picker.DocumentViewPicker(context);
    const opts = new picker.DocumentSelectOptions();
    opts.selectMode = picker.DocumentSelectMode.FOLDER;
    opts.maxSelectNumber = 1;
    const uris = await docPicker.select(opts);
    if (uris.length === 0) {
      return null;
    }

    const folderUri = uris[0];
    let folderPath = folderUri;
    try {
      const converted = new fileUri.FileUri(folderUri).path;
      if (converted && converted.length > 0) {
        folderPath = converted;
      }
    } catch (_err) {
      // Keep original URI if FileUri conversion is unsupported.
    }

    let entries: string[] = [];
    try {
      entries = await fileIo.listFile(folderPath, { recursion: true });
    } catch (_err) {
      try {
        entries = await fileIo.listFile(folderUri, { recursion: true });
        folderPath = folderUri;
      } catch (_nested) {
        entries = [];
      }
    }

    // Also try flat listing if recursion failed on specific ROM storage providers.
    if (entries.length === 0) {
      try {
        entries = await fileIo.listFile(folderPath, { recursion: false });
      } catch (_err) {
        entries = [];
      }
    }

    const localDir = HarmonyFilePicker.ensureSandboxDir(filesDir, 'LocalMusic');
    let matchedCount = 0;

    for (let i = 0; i < entries.length; i++) {
      const rel = entries[i];
      const relClean = rel.startsWith('/') ? rel.substring(1) : rel;
      if (!HarmonyFilePicker.hasSupportedAudioExt(relClean)) {
        continue;
      }
      const stagedName = relClean.replace(/[\/\\]+/g, '_');
      const targetPath = `${localDir}/${stagedName}`;
      const srcPath = folderPath.endsWith('/') ? `${folderPath}${relClean}` : `${folderPath}/${relClean}`;
      const fallbackSrc = folderUri.endsWith('/') ? `${folderUri}${relClean}` : `${folderUri}/${relClean}`;

      try {
        await HarmonyFilePicker.copyIfChanged(srcPath, targetPath);
        matchedCount++;
      } catch (_err) {
        try {
          await HarmonyFilePicker.copyIfChanged(fallbackSrc, targetPath);
          matchedCount++;
        } catch (nestedErr) {
          hilog.warn(DOMAIN, 'WhalePicker', 'Stage file skipped %{public}s: %{public}s', relClean, JSON.stringify(nestedErr));
        }
      }
    }

    const result: FolderStageResult = { localDir, matchedCount };
    return result;
  }

  /**
   * Lets the user pick audio clips via AudioViewPicker and imports copies into
   * `<filesDir>/LocalMusic/` so `whale_core.scanLocalDirectory` can index tags cleanly.
   */
  static async pickAndStageAudioFiles(
    context: common.UIAbilityContext | undefined,
    filesDir: string
  ): Promise<string | null> {
    if (context === undefined) {
      throw new Error('应用上下文尚未就绪');
    }
    const audioPicker = new picker.AudioViewPicker(context);
    const opts = new picker.AudioSelectOptions();
    opts.maxSelectNumber = 50;
    const uris = await audioPicker.select(opts);
    if (uris.length === 0) {
      return null;
    }
    const localDir = HarmonyFilePicker.ensureSandboxDir(filesDir, 'LocalMusic');

    for (let i = 0; i < uris.length; i++) {
      const uri = uris[i];
      const name = HarmonyFilePicker.resolveAudioTargetName(uri, i);
      const targetPath = `${localDir}/${name}`;
      await HarmonyFilePicker.copyUriToPath(uri, targetPath);
    }
    return localDir;
  }

  /**
   * Lets the user pick audio files from the system file manager (`DocumentViewPicker`)
   * when tracks live in Download / QQMusic / CloudMusic directories outside media library.
   */
  static async pickDocumentAudioAndStage(
    context: common.UIAbilityContext | undefined,
    filesDir: string
  ): Promise<string | null> {
    if (context === undefined) {
      throw new Error('应用上下文尚未就绪');
    }
    const docPicker = new picker.DocumentViewPicker(context);
    const opts = new picker.DocumentSelectOptions();
    opts.fileSuffixFilters = ['音频文件|.mp3,.flac,.m4a,.wav,.ogg,.opus,.aac,.wma'];
    opts.maxSelectNumber = 50;
    const uris = await docPicker.select(opts);
    if (uris.length === 0) {
      return null;
    }
    const localDir = HarmonyFilePicker.ensureSandboxDir(filesDir, 'LocalMusic');
    for (let i = 0; i < uris.length; i++) {
      const uri = uris[i];
      const name = HarmonyFilePicker.resolveAudioTargetName(uri, i);
      const targetPath = `${localDir}/${name}`;
      await HarmonyFilePicker.copyUriToPath(uri, targetPath);
    }
    return localDir;
  }

  /**
   * Opens DocumentViewPicker in FOLDER mode for download folder selection.
   * Falls back cleanly to `<filesDir>/Downloads` when cancelled or unsupported.
   */
  static async pickDownloadFolder(
    context: common.UIAbilityContext | undefined,
    filesDir: string
  ): Promise<string | null> {
    if (context === undefined) {
      return HarmonyFilePicker.ensureSandboxDir(filesDir, 'Downloads');
    }
    try {
      const docPicker = new picker.DocumentViewPicker(context);
      const opts = new picker.DocumentSelectOptions();
      opts.selectMode = picker.DocumentSelectMode.FOLDER;
      opts.maxSelectNumber = 1;
      const uris = await docPicker.select(opts);
      if (uris.length > 0) {
        return uris[0];
      }
      return null;
    } catch (err) {
      hilog.warn(DOMAIN, 'WhalePicker', 'Folder picker fallback: %{public}s', JSON.stringify(err));
      return HarmonyFilePicker.ensureSandboxDir(filesDir, 'Downloads');
    }
  }

  /**
   * Lets the user pick a local `.js` plugin file and returns its UTF-8 source text.
   */
  static async pickPluginJsCode(context: common.UIAbilityContext | undefined): Promise<string | null> {
    if (context === undefined) {
      throw new Error('应用上下文尚未就绪');
    }
    const docPicker = new picker.DocumentViewPicker(context);
    const opts = new picker.DocumentSelectOptions();
    opts.fileSuffixFilters = ['落雪自定义音源 (.js)|.js'];
    opts.maxSelectNumber = 1;
    const uris = await docPicker.select(opts);
    if (uris.length === 0) {
      return null;
    }
    return await HarmonyFilePicker.readTextFromUri(uris[0]);
  }

  /**
   * Lets the user choose a save destination via DocumentViewPicker for `.whalebkp`
   * and writes the exported sandbox archive bytes into that user-selected URI.
   */
  static async saveBackupFromSandbox(
    context: common.UIAbilityContext | undefined,
    sandboxBackupPath: string,
    defaultFilename: string
  ): Promise<string | null> {
    if (context === undefined) {
      throw new Error('应用上下文尚未就绪');
    }
    const docPicker = new picker.DocumentViewPicker(context);
    const opts = new picker.DocumentSaveOptions();
    opts.newFileNames = [defaultFilename];
    opts.fileSuffixChoices = ['WhaleMusic Backup (.whalebkp)|.whalebkp'];
    const uris = await docPicker.save(opts);
    if (uris.length === 0) {
      return null;
    }
    const destUri = uris[0];
    await HarmonyFilePicker.copyPathToUri(sandboxBackupPath, destUri);
    return destUri;
  }

  /**
   * Lets the user pick a `.whalebkp` file and stages it into `<filesDir>/import_staging.whalebkp`
   * so `whale_core.importBackup` can read it with standard POSIX file I/O.
   */
  static async pickBackupToSandbox(
    context: common.UIAbilityContext | undefined,
    filesDir: string
  ): Promise<string | null> {
    if (context === undefined) {
      throw new Error('应用上下文尚未就绪');
    }
    const docPicker = new picker.DocumentViewPicker(context);
    const opts = new picker.DocumentSelectOptions();
    opts.fileSuffixFilters = ['WhaleMusic Backup (.whalebkp)|.whalebkp'];
    opts.maxSelectNumber = 1;
    const uris = await docPicker.select(opts);
    if (uris.length === 0) {
      return null;
    }
    const stagePath = `${filesDir}/import_staging.whalebkp`;
    await HarmonyFilePicker.copyUriToPath(uris[0], stagePath);
    return stagePath;
  }

  private static extractFileName(uri: string, fallback: string): string {
    const clean = uri.split('?')[0];
    const parts = clean.split('/');
    const last = parts[parts.length - 1];
    if (last && last.length > 0) {
      try {
        return decodeURIComponent(last);
      } catch (_err) {
        return last;
      }
    }
    return fallback;
  }

  private static async copyStreamAsync(srcFd: number, dstFd: number): Promise<void> {
    const buf = new ArrayBuffer(65536);
    let readLen = await fileIo.read(srcFd, buf);
    while (readLen > 0) {
      await fileIo.write(dstFd, buf, { length: readLen });
      readLen = await fileIo.read(srcFd, buf);
    }
  }

  private static async copyIfChanged(srcUriOrPath: string, destPath: string): Promise<void> {
    const src = await fileIo.open(srcUriOrPath, fileIo.OpenMode.READ_ONLY);
    try {
      const srcStat = await fileIo.stat(src.fd);
      try {
        if (await fileIo.access(destPath)) {
          const dstStat = await fileIo.stat(destPath);
          if (dstStat.size === srcStat.size && srcStat.size > 0) {
            return;
          }
        }
      } catch (_statErr) {
        // Proceed with copy.
      }
      const dst = await fileIo.open(
        destPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE
      );
      try {
        await HarmonyFilePicker.copyStreamAsync(src.fd, dst.fd);
      } finally {
        await fileIo.close(dst.fd);
      }
    } finally {
      await fileIo.close(src.fd);
    }
  }

  private static async copyUriToPath(srcUri: string, destPath: string): Promise<void> {
    const src = await fileIo.open(srcUri, fileIo.OpenMode.READ_ONLY);
    try {
      const dst = await fileIo.open(
        destPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE
      );
      try {
        await HarmonyFilePicker.copyStreamAsync(src.fd, dst.fd);
      } finally {
        await fileIo.close(dst.fd);
      }
    } finally {
      await fileIo.close(src.fd);
    }
  }

  private static async copyPathToUri(srcPath: string, destUri: string): Promise<void> {
    const src = await fileIo.open(srcPath, fileIo.OpenMode.READ_ONLY);
    try {
      const dst = await fileIo.open(destUri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        await HarmonyFilePicker.copyStreamAsync(src.fd, dst.fd);
      } finally {
        await fileIo.close(dst.fd);
      }
    } finally {
      await fileIo.close(src.fd);
    }
  }

  private static async readTextFromUri(srcUri: string): Promise<string> {
    const src = await fileIo.open(srcUri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = await fileIo.stat(src.fd);
      const size = stat.size > 0 ? stat.size : 512 * 1024;
      const buf = new ArrayBuffer(size);
      const bytesRead = await fileIo.read(src.fd, buf);
      const view = new Uint8Array(buf, 0, bytesRead);
      const decoder = util.TextDecoder.create('utf-8');
      return decoder.decodeToString(view);
    } catch (_decodeErr) {
      return '';
    } finally {
      await fileIo.close(src.fd);
    }
  }
}

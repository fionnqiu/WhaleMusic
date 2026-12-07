import { picker, fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0026;

/**
 * Wraps `@kit.CoreFileKit` (`AudioViewPicker`, `DocumentViewPicker`, and `fileIo`)
 * to bridge user-selected media, folders, plugin JS files, and `.whalebkp` archives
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

  /**
   * Lets the user pick audio clips via AudioViewPicker and imports copies into
   * `<filesDir>/LocalMusic/` so `whale_core.scanLocalDirectory` can index tags cleanly.
   */
  static async pickAndStageAudioFiles(
    context: common.UIAbilityContext | undefined,
    filesDir: string
  ): Promise<string> {
    if (context === undefined) {
      throw new Error('UIAbilityContext not ready');
    }
    const audioPicker = new picker.AudioViewPicker(context);
    const opts = new picker.AudioSelectOptions();
    opts.maxSelectNumber = 50;
    const uris = await audioPicker.select(opts);
    const localDir = HarmonyFilePicker.ensureSandboxDir(filesDir, 'LocalMusic');

    for (let i = 0; i < uris.length; i++) {
      const uri = uris[i];
      const name = HarmonyFilePicker.extractFileName(uri, `track_${Date.now()}_${i}.mp3`);
      const targetPath = `${localDir}/${name}`;
      HarmonyFilePicker.copyUriToPath(uri, targetPath);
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
      throw new Error('UIAbilityContext not ready');
    }
    const docPicker = new picker.DocumentViewPicker(context);
    const opts = new picker.DocumentSelectOptions();
    opts.fileSuffixFilters = ['MusicFree Plugin (.js)|.js'];
    opts.maxSelectNumber = 1;
    const uris = await docPicker.select(opts);
    if (uris.length === 0) {
      return null;
    }
    return HarmonyFilePicker.readTextFromUri(uris[0]);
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
      throw new Error('UIAbilityContext not ready');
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
    HarmonyFilePicker.copyPathToUri(sandboxBackupPath, destUri);
    return destUri;
  }

  /**
   * Lets the user pick a `.whalebkp` file and stages it into `<filesDir>/import_temp.whalebkp`
   * so `whale_core.importBackup` can read it with standard POSIX file I/O.
   */
  static async pickBackupToSandbox(
    context: common.UIAbilityContext | undefined,
    filesDir: string
  ): Promise<string | null> {
    if (context === undefined) {
      throw new Error('UIAbilityContext not ready');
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
    HarmonyFilePicker.copyUriToPath(uris[0], stagePath);
    return stagePath;
  }

  private static extractFileName(uri: string, fallback: string): string {
    const clean = uri.split('?')[0];
    const parts = clean.split('/');
    const last = parts[parts.length - 1];
    if (last && last.length > 0) {
      return decodeURIComponent(last);
    }
    return fallback;
  }

  private static copyUriToPath(srcUri: string, destPath: string): void {
    const src = fileIo.openSync(srcUri, fileIo.OpenMode.READ_ONLY);
    const dst = fileIo.openSync(
      destPath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE
    );
    try {
      const buf = new ArrayBuffer(65536);
      let readLen = fileIo.readSync(src.fd, buf);
      while (readLen > 0) {
        fileIo.writeSync(dst.fd, buf, { length: readLen });
        readLen = fileIo.readSync(src.fd, buf);
      }
    } finally {
      fileIo.closeSync(src.fd);
      fileIo.closeSync(dst.fd);
    }
  }

  private static copyPathToUri(srcPath: string, destUri: string): void {
    const src = fileIo.openSync(srcPath, fileIo.OpenMode.READ_ONLY);
    const dst = fileIo.openSync(destUri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      const buf = new ArrayBuffer(65536);
      let readLen = fileIo.readSync(src.fd, buf);
      while (readLen > 0) {
        fileIo.writeSync(dst.fd, buf, { length: readLen });
        readLen = fileIo.readSync(src.fd, buf);
      }
    } finally {
      fileIo.closeSync(src.fd);
      fileIo.closeSync(dst.fd);
    }
  }

  private static readTextFromUri(srcUri: string): string {
    const src = fileIo.openSync(srcUri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = fileIo.statSync(src.fd);
      const size = stat.size > 0 ? stat.size : 512 * 1024;
      const buf = new ArrayBuffer(size);
      const bytesRead = fileIo.readSync(src.fd, buf);
      const view = new Uint8Array(buf, 0, bytesRead);
      const decoder = util.TextDecoder.create('utf-8');
      return decoder.decodeToString(view);
    } catch (_decodeErr) {
      return '';
    } finally {
      fileIo.closeSync(src.fd);
    }
  }
}

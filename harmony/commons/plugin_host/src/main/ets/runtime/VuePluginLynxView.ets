import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { AsyncCallback, BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { LynxContext, LynxModule, LynxView, MetaData, TemplateData, ModuleClassWrapper, LynxResourceRequest,
  LynxTemplateResourceFetcher, TemplateProviderResult, LynxViewClient, LynxError } from '@lynx/lynx';
import { MoviePilotRepository, RustCoreBridge } from '@moviepilot/core_rust_bridge';
import { HarmonyPluginRemoteCache } from './HarmonyPluginRemoteCache';

interface PluginManifest {
  version: number;
  controls: number;
  entries: string[];
  navKeys: Record<string, string>;
  file: string;
  sha256: string;
}

interface PluginData {
  entry: string;
  bundleUrl: string;
  initialConfig: Record<string, Object>;
}

class PageFetcher extends LynxTemplateResourceFetcher {
  url: string;
  bytes: ArrayBuffer;
  constructor(url: string, bytes: ArrayBuffer) { super(); this.url = url; this.bytes = bytes; }

  fetchTemplate(request: LynxResourceRequest, callback: AsyncCallback<TemplateProviderResult>): void {
    const result: TemplateProviderResult = {};
    if (request.url === this.url) { result.binary = this.bytes; }
    callback(null, result);
  }
  fetchSSRData(request: LynxResourceRequest, callback: AsyncCallback<ArrayBuffer>): void {
    callback(new Error('Unsupported resource') as BusinessError, new ArrayBuffer(0));
  }
}

class PageClient extends LynxViewClient {
  failed: () => void;
  constructor(failed: () => void) { super(); this.failed = failed; }
  onReceivedError(error: LynxError): void { if (error.isFatal()) { this.failed(); } }
}

class PageEvents {
  handler: (name: string, payload: string) => void;
  constructor(fn: (name: string, payload: string) => void) { this.handler = fn; }
}

class PageModule extends LynxModule {
  constructor(context: LynxContext, param: Object) { super(context, param); }
  dispatch(name: string, payload: string): void {
    (this.param as PageEvents).handler(name, payload);
  }
}

async function digest(bytes: ArrayBuffer): Promise<string> {
  const md = cryptoFramework.createMd('SHA256');
  await md.update({ data: new Uint8Array(bytes) });
  const result = await md.digest();
  let hex = '';
  for (let i = 0; i < result.data.length; i++) { hex += result.data[i].toString(16).padStart(2, '0'); }
  return hex;
}

/** 在 API 12 宿主内装载 Vue 编译产物；原生会话独占鉴权、配置提交和导航。 */
@Component
export struct VuePluginLynxView {
  @Prop @Watch('reload') pluginId: string = '';
  @Prop @Watch('reload') serverUrl: string = '';
  @Prop @Watch('reload') userName: string = '';
  @Prop @Watch('reload') surface: string = 'dataPage';
  @Prop @Watch('reload') navKey: string = '';
  onClose: () => void = () => {};
  @State private feedback: string = '';
  @State private host?: ArrayBuffer = undefined;
  private fetcher?: PageFetcher;
  private initial?: MetaData;
  private modules: Map<string, ModuleClassWrapper> = new Map();
  private clients: LynxViewClient[] = [];
  private revision: number = 0;

  aboutToAppear(): void { this.reload(); }
  aboutToDisappear(): void { this.revision++; }
  private reload(): void {
    this.open(this.surface === 'config' ? 'Config' : this.surface === 'appPage' ? 'AppPage' :
      this.surface === 'dashboard' ? 'Dashboard' : 'Page', this.navKey);
  }

  private async open(entry: string, nav: string): Promise<void> {
    const revision = ++this.revision;
    this.host = undefined;
    this.feedback = '正在加载插件…';
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const repo = MoviePilotRepository.shared();
    const pid = this.pluginId;
    const scope = this.serverUrl + '#lynx-user-' + this.userName;
    const parts = ['plugin', 'file', pid, 'dist', 'lynx'];
    const manifestUrl = RustCoreBridge.buildV3EndpointUrl(this.serverUrl, parts.concat(['manifest.json']), {});
    try {
      if (!repo.transport.isSameOriginUrl(manifestUrl)) { throw Error('插件会话已切换'); }
      let descriptor = '';
      try {
        if (!repo.transport.getCookieHeaderForUrl(manifestUrl)) { await repo.get(['media', 'source']); }
        const response = await repo.transport.execute(manifestUrl);
        if (response.status === 200) { descriptor = response.body; }
        else { this.feedback = response.status === 404 ? '此插件缺少 Lynx 插件数据页安装包' : '读取插件清单失败（HTTP ' + response.status + '）'; return; }
      } catch (err) {
        const cached = HarmonyPluginRemoteCache.readSync(ctx.cacheDir, scope, pid, '1', 'manifest.json');
        if (!cached) { throw Error('离线状态下没有缓存的 Lynx 插件数据页'); }
        descriptor = util.TextDecoder.create('utf-8').decodeWithStream(new Uint8Array(cached.buffer));
      }
      const manifest = JSON.parse(descriptor) as PluginManifest;
      if (manifest.controls !== 1 || manifest.version !== 1) { throw Error('请升级 App 以加载此插件的 Lynx 控件'); }
      const target = nav ? manifest.navKeys[nav] : entry;
      if (!manifest.entries.includes(target)) { throw Error('插件清单缺少入口 ' + (nav || entry)); }
      if (!/^[0-9a-f]{64}$/.test(manifest.sha256) || manifest.file !== manifest.sha256 + '.lynx.bundle') { throw Error('插件清单无效'); }
      const cached = HarmonyPluginRemoteCache.readSync(ctx.cacheDir, scope, pid, '1', manifest.file);
      let bytes: ArrayBuffer | null = cached ? cached.buffer : null;
      if (!bytes || await digest(bytes) !== manifest.sha256) {
        const url = RustCoreBridge.buildV3EndpointUrl(this.serverUrl, parts.concat([manifest.file]), {});
        bytes = await repo.transport.fetchBytesBounded(url, '', 4194304);
        if (!bytes || await digest(bytes) !== manifest.sha256) { throw Error('插件资源缺失或校验失败'); }
        HarmonyPluginRemoteCache.writeSync(ctx.cacheDir, scope, pid, '1', manifest.file, bytes);
      }
      const encoded = new util.TextEncoder().encodeInto(descriptor);
      HarmonyPluginRemoteCache.writeSync(ctx.cacheDir, scope, pid, '1', 'manifest.json', encoded.buffer as ArrayBuffer);
      let online = true;
      let config: Record<string, Object> = {};
      const configUrl = RustCoreBridge.buildV3EndpointUrl(this.serverUrl, ['plugin', pid], {});
      if (revision !== this.revision || !repo.transport.isSameOriginUrl(configUrl)) { return; }
      let status = 0;
      try {
        const response = await repo.get(['plugin', pid]);
        status = response.status;
        if (status === 200) { config = JSON.parse(response.body) as Record<string, Object>; }
      } catch (err) { if (status !== 0) { throw Error('插件配置格式无效'); } online = false; }
      if (online && status !== 200) { throw Error('读取插件配置失败（HTTP ' + status + '）'); }
      if (revision !== this.revision) { return; }
      const pageUrl = 'moviepilot://plugin/' + manifest.file;
      const data: PluginData = { entry: target, bundleUrl: pageUrl, initialConfig: config };
      this.initial = new MetaData(new TemplateData(JSON.stringify(data)));
      this.fetcher = new PageFetcher(pageUrl, bytes);
      const events = new PageEvents((name: string, payload: string) => {
        if (revision !== this.revision || !repo.transport.isSameOriginUrl(configUrl)) { return; }
        if (name === 'close') { this.onClose(); }
        else if (name === 'switch') { this.open(target === 'Config' ? 'Page' : 'Config', ''); }
        else if (name === 'navigate') { this.open('AppPage', JSON.parse(payload) as string); }
        else if (name === 'save' && online) {
          repo.savePluginFormModel(pid, payload).then((ok: boolean) => { if (revision === this.revision) { this.feedback = ok ? '配置已保存' : '保存失败'; } })
            .catch(() => { if (revision === this.revision) { this.feedback = '保存失败'; } });
        }
      });
      this.modules = new Map();
      this.modules.set('MoviePilotPlugin', { moduleClass: PageModule, param: events });
      this.clients = [new PageClient(() => { this.feedback = 'Lynx 插件数据页加载失败'; })];
      this.feedback = online ? '' : '离线模式，配置暂时无法保存';
      const host = ctx.resourceManager.getRawFileContentSync('controls-v1.lynx.bundle');
      this.host = host.buffer.slice(host.byteOffset, host.byteOffset + host.byteLength);
    } catch (err) { if (revision === this.revision) { this.feedback = (err as Error).message || '无法加载 Lynx 插件数据页'; } }
  }

  build() {
    Column() {
      if (this.feedback) { Text(this.feedback) }
      if (this.host) {
        LynxView({ url: 'moviepilot://host/controls-v1', buffer: this.host, metaData: this.initial,
          templateResourceFetcher: this.fetcher, modules: this.modules, clients: this.clients }).layoutWeight(1).width('100%')
      }
    }.width('100%').height('100%')
  }
}

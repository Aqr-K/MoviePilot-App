package com.moviepilot.pluginhost

import android.app.Application
import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.annotation.Keep
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import com.lynx.jsbridge.LynxMethod
import com.lynx.jsbridge.LynxModule
import com.lynx.tasm.*
import com.lynx.tasm.resourceprovider.*
import com.lynx.tasm.resourceprovider.template.*
import com.moviepilot.pluginhost.runtime.PluginRemoteDiskCache
import java.io.IOException
import java.security.MessageDigest
import kotlinx.coroutines.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.json.JSONTokener

private val http = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).build()

/** 只有宿主可以选择会话、实例与静态文件 URL。 */
private class PluginFiles(val context: Context, val session: VuePluginSessionPayload, val id: String) {
    val origin = session.serverUrl.trimEnd('/')
    private val scope = "$origin#lynx-user-${session.userId}"
    private val cookie = session.originCookies.joinToString("; ") { it.substringBefore(';').trim() }

    fun checkSession() {
        val repo = session.repository ?: return
        val auth = repo.session.value as? com.moviepilot.rustbridge.SessionState.Authenticated
        check(auth?.serverUrl == session.serverUrl && auth.token == session.authToken && auth.identity.id == session.userId) { "插件会话已切换" }
    }

    fun request(file: String? = null, config: JSONObject? = null): ByteArray {
        checkSession()
        val url = "$origin/api/v1/plugin/".toHttpUrl().newBuilder()
        if (file != null) url.addPathSegment("file")
        url.addPathSegment(id)
        if (file != null) url.addPathSegments("dist/lynx/$file")
        val req = Request.Builder().url(url.build()).header("Authorization", "Bearer ${session.authToken}").header("Cookie", cookie)
        session.repository?.buildPlaybackHeaders(url.build().toString())?.forEach { (name, value) -> req.header(name, value) }
        config?.let { req.put(it.toString().toRequestBody("application/json".toMediaType())) }
        http.newCall(req.build()).execute().use {
            check(it.isSuccessful) { if (it.code == 404 && file != null) "此插件缺少 Lynx 插件数据页安装包" else "请求插件失败（HTTP ${it.code}）" }
            val body = checkNotNull(it.body).source()
            check(!body.request(4 * 1024 * 1024 + 1L)) { "插件文件过大" }
            return body.readByteArray()
        }
    }

    fun read(name: String) = PluginRemoteDiskCache.read(context, scope, id, "1", name)?.bytes
    fun cache(name: String, data: ByteArray) = PluginRemoteDiskCache.write(context, scope, id, "1", name, data, "application/octet-stream")

    suspend fun load(entry: String, navKey: String?): LoadedPage {
        checkSession()
        session.repository?.primeResourceCookie()
        val descriptor = try { request("manifest.json") } catch (e: IOException) {
            read("manifest.json") ?: throw e
        }
        val manifest = JSONObject(descriptor.decodeToString())
        check(manifest.getInt("version") == 1 && manifest.getInt("controls") == 1) { "请升级 App 以加载此插件的 Lynx 控件" }
        val target = if (navKey.isNullOrEmpty()) entry else manifest.getJSONObject("navKeys").optString(navKey)
        val entries = manifest.getJSONArray("entries")
        check((0 until entries.length()).any { entries.getString(it) == target }) { "插件清单缺少入口 ${navKey ?: entry}" }
        val hash = manifest.getString("sha256")
        val file = manifest.getString("file")
        check(hash.matches(Regex("[0-9a-f]{64}")) && file == "$hash.lynx.bundle") { "插件清单无效" }
        fun valid(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) } == hash
        val bytes = read(file)?.takeIf(::valid) ?: request(file).also {
            check(valid(it)) { "插件资源校验失败" }
            cache(file, it)
        }
        cache("manifest.json", descriptor)
        val config = try { JSONObject(request().decodeToString()) } catch (_: IOException) { null }
        val url = "moviepilot://plugin/$file"
        val data = JSONObject().put("bundleUrl", url).put("entry", target).put("initialConfig", config ?: JSONObject())
        return LoadedPage(url, bytes, data.toString(), config != null)
    }
}

private class LoadedPage(val url: String, val bytes: ByteArray, val data: String, val online: Boolean)

/** 每个 LynxView 私有的事件门面，销毁后取消投递。 */
@Keep
class PluginLynxActions(context: Context, parameter: Any) : LynxModule(context, parameter) {
    @Suppress("UNCHECKED_CAST")
    private var action = parameter as? ((String, String) -> Unit)
    @LynxMethod
    fun dispatch(name: String, value: String) {
        Handler(Looper.getMainLooper()).post { action?.invoke(name, value) }
    }
    override fun destroy() { action = null; super.destroy() }
}

/** 将插件实例的配置、页面和导航入口加载到同一个版本化 Lynx 控件宿主。 */
@Composable
internal fun VuePluginLynxView(pluginId: String, session: VuePluginSessionPayload, surface: VuePluginSurface,
                               onExit: (() -> Unit)?, modifier: Modifier, initialEntry: String? = null) {
    val context = LocalContext.current
    val files = remember(session, pluginId) { PluginFiles(context.applicationContext, session, pluginId) }
    var entry by remember(files, surface, initialEntry) { mutableStateOf(initialEntry ?: if (surface == VuePluginSurface.Config) "Config" else if (surface is VuePluginSurface.AppPage) "AppPage" else "Page") }
    var nav by remember(files, surface) { mutableStateOf((surface as? VuePluginSurface.AppPage)?.navKey) }
    var page by remember(files, entry, nav) { mutableStateOf<LoadedPage?>(null) }
    var error by remember(files, entry, nav) { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    LaunchedEffect(files, entry, nav) {
        try { page = withContext(Dispatchers.IO) { files.load(entry, nav) } }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = e.message ?: "无法加载 Lynx 插件数据页" }
    }
    Column(modifier) {
        if (error.isNotEmpty()) Text(error)
        val loaded = page
        if (loaded == null) { if (error.isEmpty()) Text("正在加载插件…") }
        else key(loaded) {
            if (!loaded.online) Text("离线模式，配置暂时无法保存")
            AndroidView(modifier = Modifier.fillMaxSize(), factory = { ctx ->
                LynxEnv.inst().init(ctx.applicationContext as Application, null, null, null)
                val builder = LynxView.builder()
                builder.setEnableGenericResourceFetcher(LynxBooleanOption.TRUE)
                builder.setTemplateResourceFetcher(object : LynxTemplateResourceFetcher() {
                    override fun fetchTemplate(req: LynxResourceRequest, cb: LynxResourceCallback<TemplateProviderResult>) {
                        cb.onResponse(if (req.url == loaded.url) LynxResourceResponse.onSuccess(TemplateProviderResult.fromBinary(loaded.bytes)) else LynxResourceResponse.onFailed(IllegalArgumentException()) as LynxResourceResponse<TemplateProviderResult>)
                    }
                    override fun fetchSSRData(req: LynxResourceRequest, cb: LynxResourceCallback<ByteArray>) {
                        cb.onResponse(LynxResourceResponse.onFailed(IllegalArgumentException()) as LynxResourceResponse<ByteArray>)
                    }
                })
                val dispatch: (String, String) -> Unit = { name, value ->
                    when (name) {
                        "close" -> onExit?.invoke()
                        "navigate" -> (runCatching { JSONTokener(value).nextValue() }.getOrNull() as? String)?.let { nav = it }
                        "switch" -> { entry = if (entry == "Config") "Page" else "Config"; nav = null }
                        "save" -> if (loaded.online) scope.launch {
                            error = try {
                                files.checkSession()
                                val saved = session.repository?.savePluginFormModel(pluginId, JSONObject(value).toString())
                                    ?: withContext(Dispatchers.IO) { JSONObject(files.request(config = JSONObject(value)).decodeToString()).optBoolean("success") }
                                if (saved) "配置已保存" else "保存失败"
                            } catch (e: Exception) { "保存失败" }
                        }
                    }
                    Unit
                }
                builder.registerModule("MoviePilotPlugin", PluginLynxActions::class.java, dispatch)
                builder.build(ctx).also { view ->
                    view.addLynxViewClient(object : LynxViewClient() {
                        override fun onReceivedError(err: LynxError) { if (err.isFatal) view.post { error = "Lynx 插件数据页加载失败" } }
                    })
                    val host = ctx.assets.open("controls-v1.lynx.bundle").use { it.readBytes() }
                    view.renderTemplateWithBaseUrl(host, loaded.data, "moviepilot://host/controls-v1")
                }
            }, onRelease = { it.destroy() })
        }
    }
}

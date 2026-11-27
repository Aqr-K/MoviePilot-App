package com.moviepilot.pluginhost

import android.app.Application
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import com.lynx.tasm.LynxEnv
import com.lynx.tasm.LynxView
import com.lynx.tasm.LynxViewClient
import com.lynx.tasm.LynxError
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.Base64

/** 数据页根节点内随已鉴权响应交付的独立模板与实例数据。 */
internal class PluginLynxPage(val bytes: ByteArray, val data: String) {
    companion object {
        /** 校验扩展版本、模板大小与实例数据，非法扩展交回普通页面。 */
        fun from(nodes: JsonArray): PluginLynxPage? {
            val root = nodes.singleOrNull() as? JsonObject ?: return null
            val descriptor = root["lynx"] as? JsonObject ?: return null
            if (descriptor["version"] != JsonPrimitive(1)) return null
            val bundle = descriptor["bundle"] as? JsonPrimitive ?: return null
            if (!bundle.isString) return null
            val encoded = bundle.content
            if (encoded.length !in 1..1_398_104) return null
            val bytes = runCatching { Base64.getDecoder().decode(encoded) }.getOrNull() ?: return null
            if (bytes.size !in 1..1_048_576) return null
            val data = descriptor["initialData"] ?: JsonObject(emptyMap())
            return if (data is JsonObject) PluginLynxPage(bytes, data.toString()) else null
        }
    }
}

/** 模板或实例数据更新时重新构造视图，卸载页面时释放 JS 运行环境。 */
@Composable
internal fun PluginLynxView(page: PluginLynxPage, modifier: Modifier, onFailure: () -> Unit) {
    key(page) {
        AndroidView(
            modifier = modifier,
            factory = { context ->
                LynxEnv.inst().init(context.applicationContext as Application, null, null, null)
                LynxView.builder().build(context).also { view ->
                    view.addLynxViewClient(object : LynxViewClient() {
                        override fun onReceivedError(error: LynxError) {
                            if (error.isFatal) view.post { onFailure() }
                        }

                        override fun onLoadFailed(message: String?) {
                            view.post { onFailure() }
                        }
                    })
                    view.renderTemplateWithBaseUrl(page.bytes, page.data, "moviepilot://plugin/page")
                }
            },
            onRelease = { it.destroy() },
        )
    }
}

package local.sysadmintool.core

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext

/** Переход в другой инструмент с подставленным адресом (из меню устройства). */
object ToolRouter {
    enum class Action { PING, MTR, SNMP, PORTSCAN, WAKE, MONITOR }
    data class Request(val action: Action, val host: String, val mac: String = "", val name: String = "", val port: Int = 0)

    var request by mutableStateOf<Request?>(null)

    fun send(a: Action, host: String, mac: String = "", name: String = "", port: Int = 0) {
        request = Request(a, host, mac, name, port)
    }
}

private fun validMac(m: String?) = m != null && Regex("^([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$").matches(m) && m != "00:00:00:00:00:00"

/** Выпадающее меню действий для устройства: открыть, подключиться, диагностировать, скопировать. */
@Composable
fun DeviceMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    ip: String,
    mac: String? = null,
    name: String? = null,
    port: Int = 0,
    scheme: String? = null,
    onEdit: (() -> Unit)? = null,
) {
    val ctx = LocalContext.current
    val h = if (':' in ip) "[$ip]" else ip
    fun item(text: String, action: () -> Unit): @Composable () -> Unit = {
        DropdownMenuItem(text = { Text(text) }, onClick = { onDismiss(); action() })
    }
    DropdownMenu(expanded, onDismiss) {
        if (onEdit != null) { item("Имя, заметка и тип…", onEdit)(); HorizontalDivider() }
        if (scheme != null && port > 0) item("Открыть $scheme://…:$port") { openUri(ctx, "$scheme://$h:$port/") }()
        item("Открыть в браузере (http)") { openUri(ctx, "http://$h/") }()
        item("Открыть в браузере (https)") { openUri(ctx, "https://$h/") }()
        item("Подключиться по SSH") { openUri(ctx, "ssh://$h", "Нет приложения для SSH (например, Termux или JuiceSSH)") }()
        if (port > 0 && scheme == null) item("Проверить порт $port") { ToolRouter.send(ToolRouter.Action.PORTSCAN, ip, port = port) }()
        HorizontalDivider()
        item("Ping") { ToolRouter.send(ToolRouter.Action.PING, ip) }()
        item("MTR (трассировка)") { ToolRouter.send(ToolRouter.Action.MTR, ip) }()
        item("Опросить по SNMP") { ToolRouter.send(ToolRouter.Action.SNMP, ip) }()
        item("Сканировать порты") { ToolRouter.send(ToolRouter.Action.PORTSCAN, ip) }()
        item("Добавить в мониторинг") { ToolRouter.send(ToolRouter.Action.MONITOR, ip, name = name.orEmpty()) }()
        if (validMac(mac)) item("Разбудить (Wake-on-LAN)") { ToolRouter.send(ToolRouter.Action.WAKE, ip, mac!!, name.orEmpty()) }()
        HorizontalDivider()
        item("Скопировать IP") { copy(ctx, ip) }()
        if (validMac(mac)) item("Скопировать MAC") { copy(ctx, mac!!) }()
        if (!name.isNullOrEmpty()) item("Скопировать имя") { copy(ctx, name) }()
    }
}

fun openUri(ctx: Context, uri: String, notFound: String = "Нет приложения, которое может открыть ссылку") {
    try {
        ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uri)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (e: ActivityNotFoundException) {
        Toast.makeText(ctx, notFound, Toast.LENGTH_LONG).show()
    }
}

fun copy(ctx: Context, text: String) {
    ctx.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("SysAdmin Tool", text))
    Toast.makeText(ctx, "Скопировано: $text", Toast.LENGTH_SHORT).show()
}

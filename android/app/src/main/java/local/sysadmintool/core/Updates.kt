package local.sysadmintool.core

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/** Проверка новой версии на GitHub. Программа только сообщает о ней: скачивает и ставит пользователь. */
class Updates(private val ctx: Context) {
    private val prefs = Prefs(ctx)
    val version: String = try { ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName } catch (_: Exception) { null } ?: "0"
    var auto by mutableStateOf(!prefs.bool("updates.off")); private set
    var status by mutableStateOf(""); private set
    var checking by mutableStateOf(false); private set
    private var latest by mutableStateOf(prefs.string("updates.latest")?.let { number(it) })

    /** Номер новой версии, если она новее этой. */
    val available get() = latest?.takeIf { newer(it, version) }

    fun changeAuto(v: Boolean) { auto = v; prefs.setBool("updates.off", !v) }

    fun open() {
        val v = available ?: return
        try { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/$REPO/releases/tag/v$v")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
        catch (_: android.content.ActivityNotFoundException) { status = "На телефоне нет браузера" }
    }

    suspend fun check() {
        if (checking) return
        checking = true; status = "Проверяю…"
        try {
            val v = withContext(Dispatchers.IO) {
                val c = URL("https://api.github.com/repos/$REPO/releases/latest").openConnection() as HttpURLConnection
                try {
                    c.connectTimeout = 15_000; c.readTimeout = 15_000
                    c.setRequestProperty("User-Agent", "SysAdminTool"); c.setRequestProperty("Accept", "application/vnd.github+json")
                    if (c.responseCode != 200) null else number(JSONObject(c.inputStream.bufferedReader().use { it.readText() }).getString("tag_name"))
                } catch (_: java.io.IOException) { null } catch (_: org.json.JSONException) { null } finally { c.disconnect() }
            }
            if (v == null) { status = "Не удалось проверить: GitHub не ответил"; return }
            latest = v; prefs.setString("updates.latest", v); prefs.setLong("updates.last", System.currentTimeMillis())
            status = if (available == null) "Установлена последняя версия" else "Доступна версия $v"
        } finally { checking = false }
    }

    /** Раз в сутки, пока программа открыта. */
    suspend fun loop() {
        while (true) {
            if (auto && System.currentTimeMillis() - prefs.long("updates.last") > 86_400_000) { check(); status = "" }
            delay(3_600_000)
        }
    }

    companion object {
        private const val REPO = "khushik-karim/sysadmin-tool"

        /** Номер из метки выпуска «v1.14». Он попадает в адрес страницы, поэтому допускаются только цифры и точки. */
        fun number(tag: String): String? = tag.takeIf { it.matches(Regex("v?[0-9]{1,5}(\\.[0-9]{1,5}){1,3}")) }?.removePrefix("v")

        fun newer(a: String, b: String): Boolean {
            val x = a.split(".").map { it.toIntOrNull() ?: 0 }; val y = b.split(".").map { it.toIntOrNull() ?: 0 }
            for (i in 0 until maxOf(x.size, y.size)) { val d = x.getOrElse(i) { 0 } - y.getOrElse(i) { 0 }; if (d != 0) return d > 0 }
            return false
        }
    }
}

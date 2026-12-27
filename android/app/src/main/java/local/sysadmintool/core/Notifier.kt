package local.sysadmintool.core

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import local.sysadmintool.MainActivity
import local.sysadmintool.R
import org.json.JSONArray
import org.json.JSONObject

/** Системные уведомления (мониторинг узлов, сроки сертификатов). */
object Notifier {
    private const val CHANNEL = "alerts"

    fun canPost(ctx: Context) = Build.VERSION.SDK_INT < 33 ||
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    fun send(ctx: Context, key: String, title: String, body: String) {
        if (!canPost(ctx)) return
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Оповещения", NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(
            ctx, 0, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_alert)
            .setContentTitle(title)
            .setContentText(body).setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try { NotificationManagerCompat.from(ctx).notify(key.hashCode(), n) } catch (_: SecurityException) {}
    }
}

/** Запрос разрешения на уведомления (Android 13+); на старых версиях сразу true. */
@Composable
fun rememberNotificationRequest(onResult: (Boolean) -> Unit): () -> Unit {
    val ctx = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { onResult(it) }
    return {
        if (Notifier.canPost(ctx)) onResult(true)
        else if (Build.VERSION.SDK_INT >= 33) launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
    }
}

/** Небольшие списки и настройки в SharedPreferences. */
class Prefs(ctx: Context) {
    private val sp = ctx.getSharedPreferences("sysadmin", Context.MODE_PRIVATE)

    fun bool(key: String, def: Boolean = false) = sp.getBoolean(key, def)
    fun setBool(key: String, v: Boolean) = sp.edit().putBoolean(key, v).apply()
    fun long(key: String, def: Long = 0) = sp.getLong(key, def)
    fun setLong(key: String, v: Long) = sp.edit().putLong(key, v).apply()
    fun string(key: String): String? = sp.getString(key, null)
    fun setString(key: String, v: String) = sp.edit().putString(key, v).apply()

    fun objects(key: String): List<JSONObject>? = string(key)?.let { s ->
        try { JSONArray(s).let { a -> (0 until a.length()).map { a.getJSONObject(it) } } } catch (e: Exception) { null }
    }

    fun setObjects(key: String, list: List<JSONObject>) = setString(key, JSONArray(list).toString())
}

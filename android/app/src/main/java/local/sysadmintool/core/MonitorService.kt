package local.sysadmintool.core

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.Settings
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.snapshots.ObserverHandle
import androidx.compose.runtime.snapshots.Snapshot
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import local.sysadmintool.MainActivity
import local.sysadmintool.R
import local.sysadmintool.tools.MonitorState

/** Постоянная служба: пока она работает, Android не останавливает мониторинг при закрытом приложении. */
class MonitorService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var wake: PowerManager.WakeLock? = null
    private var observer: ObserverHandle? = null

    override fun onBind(intent: Intent?): IBinder? = null

    @SuppressLint("WakelockTimeout")
    override fun onCreate() {
        super.onCreate()
        val m = MonitorState.get(this)
        val type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
        try {
            ServiceCompat.startForeground(this, ID, notification(m.summary, m.downCount), type)
        } catch (e: Exception) { stopSelf(); return }
        // Без этого при погашенном экране процессор засыпает и проверки идут с большими перерывами.
        wake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "sysadmintool:monitor").apply { acquire() }
        m.resumeIfNeeded()
        LanAgents.get(this).start()
        SnmpWatch.get(this).start()
        LanWatch.get(this).start()
        ConfigWatch.get(this).start()
        Digest.get(this).start()
        local.sysadmintool.tools.CertsState.get(this)
        // Об изменениях состояния обычно сообщает экран на Compose. После перезагрузки экрана нет, поэтому рассылаем сами.
        val writes = Channel<Unit>(Channel.CONFLATED)
        observer = Snapshot.registerGlobalWriteObserver { writes.trySend(Unit) }
        scope.launch { for (w in writes) Snapshot.sendApplyNotifications() }
        scope.launch {
            snapshotFlow { Triple(m.summary, m.downCount, m.running && m.background) }.distinctUntilChanged().collect { (text, down, needed) ->
                if (needed) getSystemService(NotificationManager::class.java).notify(ID, notification(text, down)) else stopSelf()
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) MonitorState.get(this).stop()
        return START_STICKY
    }

    override fun onDestroy() {
        observer?.dispose()
        scope.cancel()
        wake?.takeIf { it.isHeld }?.release()
        super.onDestroy()
    }

    private fun notification(text: String, down: Int): Notification {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Мониторинг в фоне", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 1, Intent(this, MonitorService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_alert)
            .setContentTitle(if (down > 0) "Недоступно узлов: $down" else "Мониторинг узлов")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(0, "Остановить", stop)
            .build()
    }

    companion object {
        private const val ID = 4100
        private const val CHANNEL = "monitor"
        private const val ACTION_STOP = "local.sysadmintool.MONITOR_STOP"

        fun start(ctx: Context) {
            // Из фона Android может запретить запуск службы: тогда она стартует при открытии приложения.
            try { ContextCompat.startForegroundService(ctx, Intent(ctx, MonitorService::class.java)) } catch (_: Exception) {}
        }

        fun batteryUnrestricted(ctx: Context) = ctx.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(ctx.packageName)

        @SuppressLint("BatteryLife")
        fun askBattery(ctx: Context) {
            try {
                ctx.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${ctx.packageName}")))
            } catch (_: Exception) {
                try { ctx.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) } catch (_: Exception) {}
            }
        }
    }
}

/** После перезагрузки или обновления продолжить мониторинг, если он работал в фоне. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val p = Prefs(ctx)
        if (p.bool("monitor.running") && p.bool("monitor.background")) MonitorService.start(ctx)
    }
}

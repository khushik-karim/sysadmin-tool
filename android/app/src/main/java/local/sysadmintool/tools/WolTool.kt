package local.sysadmintool.tools

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.IPv4
import local.sysadmintool.core.NetInfo
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.SectionCard
import org.json.JSONArray
import org.json.JSONObject
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

data class WolDevice(val name: String, val mac: String, val target: String, val port: Int)

object Wol {
    fun parseMac(s: String): ByteArray? {
        val hex = s.trim().replace(Regex("[:\\-. ]"), "")
        if (hex.length != 12 || !hex.all { it.isDigit() || it.lowercaseChar() in 'a'..'f' }) return null
        return ByteArray(6) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    }

    /** Magic packet: 6×FF + 16 повторов MAC = 102 байта. */
    fun packet(mac: ByteArray) = ByteArray(102).also { p ->
        repeat(6) { p[it] = 0xFF.toByte() }
        for (i in 0 until 16) mac.copyInto(p, 6 + i * 6)
    }

    fun send(mac: ByteArray, target: String, port: Int) {
        val pkt = packet(mac)
        DatagramSocket().use { s ->
            s.broadcast = true
            s.send(DatagramPacket(pkt, pkt.size, InetAddress.getByName(target), port))
        }
    }
}

class WolState(private val ctx: Context) {
    var name by mutableStateOf("")
    var mac by mutableStateOf("")
    var target by mutableStateOf(defaultBroadcast())
    var port by mutableStateOf("9")
    var status by mutableStateOf("")
    var statusOk by mutableStateOf(true)
    val devices = mutableStateListOf<WolDevice>().also { it.addAll(load()) }

    private val prefs get() = ctx.getSharedPreferences("wol", Context.MODE_PRIVATE)

    private fun load(): List<WolDevice> = try {
        val arr = JSONArray(ctx.getSharedPreferences("wol", Context.MODE_PRIVATE).getString("devices", "[]"))
        (0 until arr.length()).map {
            val o = arr.getJSONObject(it)
            WolDevice(o.getString("name"), o.getString("mac"), o.getString("target"), o.getInt("port"))
        }
    } catch (e: Exception) { emptyList() }

    private fun save() {
        val arr = JSONArray()
        devices.forEach { arr.put(JSONObject().put("name", it.name).put("mac", it.mac).put("target", it.target).put("port", it.port)) }
        prefs.edit().putString("devices", arr.toString()).apply()
    }

    fun defaultBroadcast(): String {
        val a = NetInfo.active(ctx)?.ipv4 ?: return "255.255.255.255"
        val v = IPv4.parse(a.address) ?: return "255.255.255.255"
        val bc = (v and IPv4.mask(a.prefix)) or (IPv4.mask(a.prefix).inv() and 0xFFFFFFFFL)
        return IPv4.str(bc)
    }

    suspend fun send(d: WolDevice) {
        val m = Wol.parseMac(d.mac) ?: run { status = "Некорректный MAC: ${d.mac}"; statusOk = false; return }
        val p = d.port.takeIf { it in 1..65535 } ?: run { status = "Некорректный порт"; statusOk = false; return }
        try {
            withContext(Dispatchers.IO) { Wol.send(m, d.target, p) }
            status = "Magic packet (102 байта) отправлен на ${d.target}:$p для ${d.mac.uppercase()}"
            statusOk = true
        } catch (e: Exception) {
            status = "Ошибка отправки: ${e.message}"; statusOk = false
        }
    }

    fun current() = WolDevice(name.trim().ifEmpty { mac.trim() }, mac.trim(), target.trim(), port.toIntOrNull() ?: 0)

    fun saveCurrent() {
        val d = current()
        if (Wol.parseMac(d.mac) == null) { status = "Некорректный MAC"; statusOk = false; return }
        devices.removeAll { it.mac.equals(d.mac, true) }
        devices += d
        save()
        status = "Сохранено: ${d.name}"; statusOk = true
    }

    /** Устройства из резервной копии: у тех, что уже есть (по MAC), обновляются название и адрес. */
    fun merge(list: List<local.sysadmintool.core.Backup.Wake>): String {
        var added = 0; var updated = 0; var same = 0
        for (d in list) {
            val mac = Wol.parseMac(d.mac)
            val i = devices.indexOfFirst { x -> Wol.parseMac(x.mac)?.contentEquals(mac) == true }
            val new = WolDevice(d.name, if (i >= 0) devices[i].mac else d.mac, d.target, d.port)
            when {
                i < 0 -> { devices += new; added++ }
                devices[i] == new -> same++
                else -> { devices[i] = new; updated++ }
            }
        }
        save()
        return local.sysadmintool.core.Backup.summary(added, updated, same)
    }

    fun remove(d: WolDevice) { devices.remove(d); save() }
}

@Composable
fun WolScreen(s: WolState) {
    val scope = rememberCoroutineScope()
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        SectionCard("Устройство") {
            OutlinedTextField(s.name, { s.name = it }, label = { Text("Название (необязательно)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            OutlinedTextField(s.mac, { s.mac = it }, label = { Text("MAC-адрес, напр. AA:BB:CC:DD:EE:FF") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                isError = s.mac.isNotBlank() && Wol.parseMac(s.mac) == null)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(s.target, { s.target = it }, label = { Text("Broadcast / IP") }, singleLine = true, modifier = Modifier.weight(2f))
                OutlinedTextField(s.port, { s.port = it.filter(Char::isDigit) }, label = { Text("Порт") }, singleLine = true, modifier = Modifier.weight(1f))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { scope.launch { s.send(s.current()) } }) {
                    Icon(Icons.Filled.PowerSettingsNew, null); Text(" Разбудить")
                }
                FilledTonalButton(onClick = { s.saveCurrent() }) { Text("Сохранить") }
            }
            if (s.status.isNotEmpty()) Text(s.status, color = if (s.statusOk) local.sysadmintool.ui.Green else MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
        }

        SectionCard("Сохранённые") {
            if (s.devices.isEmpty()) Text("Пока пусто", color = MaterialTheme.colorScheme.onSurfaceVariant)
            s.devices.forEach { d ->
                HorizontalDivider()
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(d.name)
                        Text("${d.mac.uppercase()}  →  ${d.target}:${d.port}", fontFamily = Mono, style = MaterialTheme.typography.bodySmall)
                    }
                    IconButton(onClick = { scope.launch { s.send(d) } }) { Icon(Icons.Filled.PowerSettingsNew, "Разбудить", tint = MaterialTheme.colorScheme.primary) }
                    IconButton(onClick = { s.remove(d) }) { Icon(Icons.Filled.Delete, "Удалить") }
                }
            }
        }
        Text(
            "Целевой компьютер должен быть подключён кабелем и иметь включённый Wake-on-LAN в BIOS/UEFI и настройках сетевой карты.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
